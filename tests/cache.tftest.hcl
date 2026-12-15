# The optional cache service (cache.tf; github-actions-runner-controller docs/architecture/cache-service.md): off unless
# `cache_image` is set, and when on a bucket, an account and a Cloud Run service in the runners' region. Runs against a mock google
# provider (no credentials).
mock_provider "google" {}

# The mock fills computed values with random strings, which the provider's own validation rejects for IAM members.
override_resource {
  target = google_service_account.controller_runtime
  values = {
    email  = "controller-runtime@acme-runners.iam.gserviceaccount.com"
    member = "serviceAccount:controller-runtime@acme-runners.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.runner
  values = {
    email  = "runner@acme-runners.iam.gserviceaccount.com"
    member = "serviceAccount:runner@acme-runners.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.sweep
  values = {
    email  = "controller-sweep@acme-runners.iam.gserviceaccount.com"
    member = "serviceAccount:controller-sweep@acme-runners.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.cache
  values = {
    email  = "cache-runtime@acme-runners.iam.gserviceaccount.com"
    member = "serviceAccount:cache-runtime@acme-runners.iam.gserviceaccount.com"
    name   = "projects/acme-runners/serviceAccounts/cache-runtime@acme-runners.iam.gserviceaccount.com"
  }
}

override_data {
  target = data.google_project.this
  values = {
    number = "123456789012"
  }
}

variables {
  project_id                 = "acme-runners"
  location                   = "europe-west3"
  batch_location             = "europe-west10"
  github_org_id              = 7654321
  github_app_id              = 1
  github_app_installation_id = 2
  github_runner_group_id     = 3
  controller_image           = "europe-west3-docker.pkg.dev/acme-runners/cloudrun/controller:v0.1.0"
  runner_tiers = {
    gcp-medium = { machine_type = "e2-standard-2", boot_disk_gb = 20, max_runners = 1 }
  }
}

run "the_cache_is_off_by_default_and_creates_nothing" {
  # An installation that does not set `cache_image` must plan with no change after upgrading the module.
  command = plan

  assert {
    condition = (
      length(google_storage_bucket.cache) == 0
      && length(google_storage_bucket_iam_member.cache_objects) == 0
      && length(google_service_account.cache) == 0
      && length(google_service_account_iam_member.cache_signs_as_itself) == 0
      && length(google_cloud_run_v2_service.cache) == 0
    )
    error_message = "with cache_image unset the module must create no cache resource"
  }

  assert {
    condition     = output.cache_url == null
    error_message = "with the cache off there is no URL to hand to the controller"
  }
}

run "the_cache_bucket_is_a_private_standard_bucket_in_the_runners_region" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    # The project id is globally unique, so the name cannot collide with another unit's bucket, and it is fixed, as every name of
    # the unit is.
    condition     = google_storage_bucket.cache[0].name == "acme-runners-gh-cache"
    error_message = "the cache bucket must be named <project>-gh-cache"
  }

  assert {
    # Bucket locations are upper case in the API; the comparison is on the region.
    condition     = lower(google_storage_bucket.cache[0].location) == "europe-west10"
    error_message = "the cache bucket must be in batch_location, next to the runners, and not in location"
  }

  assert {
    # Compose needs every source in Standard class.
    condition     = google_storage_bucket.cache[0].storage_class == "STANDARD"
    error_message = "the cache bucket must be Standard class"
  }

  assert {
    condition     = google_storage_bucket.cache[0].uniform_bucket_level_access == true && google_storage_bucket.cache[0].public_access_prevention == "enforced"
    error_message = "the cache bucket must have uniform access and enforced public access prevention"
  }

  assert {
    # Deleted blocks and reservations must stop billing at once.
    condition     = one(google_storage_bucket.cache[0].versioning).enabled == false && one(google_storage_bucket.cache[0].soft_delete_policy).retention_duration_seconds == 0
    error_message = "the cache bucket must have versioning and soft delete off"
  }

  assert {
    # Its contents are a cache: turning the cache off, or replacing the bucket, must not fail because the bucket holds entries.
    condition     = google_storage_bucket.cache[0].force_destroy == true
    error_message = "the cache bucket must be destroyable with its objects"
  }
}

run "the_cache_bucket_evicts_by_lifecycle_alone" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    # One string per rule, because the rule's attributes come back as lists and numbers that a literal object does not equal.
    condition = toset([
      for r in google_storage_bucket.cache[0].lifecycle_rule :
      "${one(r.action).type} ${join(",", one(r.condition).matches_prefix)} age=${coalesce(one(r.condition).age, "none")} custom=${coalesce(one(r.condition).days_since_custom_time, "none")}"
      ]) == toset([
      "Delete uploads/ age=1 custom=none",
      "Delete pending/ age=1 custom=none",
      "Delete entries/ age=none custom=7",
    ])
    error_message = "the cache bucket must have exactly the three lifecycle rules of the design: uploads/ and pending/ after a day, entries/ seven days after their customTime"
  }

  assert {
    # Sending age 0 with the entries rule would add a condition that every object meets; harmless, but not what the design says.
    condition     = alltrue([for r in google_storage_bucket.cache[0].lifecycle_rule : one(r.condition).send_age_if_zero != true])
    error_message = "no lifecycle rule may send an age of zero"
  }
}

run "the_cache_account_reaches_its_bucket_and_signs_as_itself_and_nothing_else" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    condition     = google_service_account.cache[0].account_id == "cache-runtime"
    error_message = "the cache account must keep its fixed name"
  }

  assert {
    condition = (
      google_storage_bucket_iam_member.cache_objects[0].bucket == google_storage_bucket.cache[0].name
      && google_storage_bucket_iam_member.cache_objects[0].role == "roles/storage.objectUser"
      && google_storage_bucket_iam_member.cache_objects[0].member == "serviceAccount:cache-runtime@acme-runners.iam.gserviceaccount.com"
      && length(google_storage_bucket_iam_member.cache_objects[0].condition) == 0
    )
    error_message = "the cache account must hold roles/storage.objectUser on the cache bucket"
  }

  assert {
    # signBlob on itself, for the V4 signed download URLs; no key file exists.
    condition = (
      google_service_account_iam_member.cache_signs_as_itself[0].service_account_id == "projects/acme-runners/serviceAccounts/cache-runtime@acme-runners.iam.gserviceaccount.com"
      && google_service_account_iam_member.cache_signs_as_itself[0].role == "roles/iam.serviceAccountTokenCreator"
      && google_service_account_iam_member.cache_signs_as_itself[0].member == "serviceAccount:cache-runtime@acme-runners.iam.gserviceaccount.com"
    )
    error_message = "the cache account must hold roles/iam.serviceAccountTokenCreator on itself alone"
  }

  assert {
    # No project role: the eight grantable roles are unchanged, and none of them names the cache account.
    condition = length(concat(
      [for k, b in google_project_iam_member.controller_runtime : k if b.member == google_service_account.cache[0].member],
      [for k, b in google_project_iam_member.runner : k if b.member == google_service_account.cache[0].member],
    )) == 0 && length(google_project_iam_member.controller_runtime) == 6 && length(google_project_iam_member.runner) == 2
    error_message = "the cache account must hold no project role, and the cache must add none"
  }

  assert {
    condition     = length([for k, b in google_secret_manager_secret_iam_member.controller_accessor : k if b.member == google_service_account.cache[0].member]) == 0
    error_message = "the cache account must not read the controller's secrets"
  }

  assert {
    # A job can read the runner account's token, so the runner must get no access to the bucket.
    condition     = google_storage_bucket_iam_member.cache_objects[0].member != google_service_account.runner.member
    error_message = "the runner account must not reach the cache bucket"
  }
}

run "the_cache_service_runs_in_the_runners_region_with_the_designed_shape" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].name == "cache" && google_cloud_run_v2_service.cache[0].location == "europe-west10"
    error_message = "the cache service must be named cache and be in batch_location, not in location"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].containers[0].image == var.cache_image
    error_message = "the cache service must run exactly cache_image"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].service_account == "cache-runtime@acme-runners.iam.gserviceaccount.com"
    error_message = "the cache service must run as cache-runtime"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].invoker_iam_disabled == true
    error_message = "the runners hold no Google identity for the cache, so the invoker check must be off"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].ingress == "INGRESS_TRAFFIC_INTERNAL_ONLY"
    error_message = "the cache service must default to internal ingress"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].scaling[0].min_instance_count == 0 && google_cloud_run_v2_service.cache[0].template[0].scaling[0].max_instance_count == 1
    error_message = "the cache service must scale to zero and run one instance at most, as the controller does"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].containers[0].resources[0].cpu_idle == true
    error_message = "the cache service must bill CPU only during requests"
  }

  assert {
    # h2c is what makes Cloud Run speak HTTP/2 to the container, which lifts the 32 MiB request limit of an HTTP/1 server.
    condition     = one(google_cloud_run_v2_service.cache[0].template[0].containers[0].ports).name == "h2c" && one(google_cloud_run_v2_service.cache[0].template[0].containers[0].ports).container_port == 8080
    error_message = "the cache service must take end-to-end HTTP/2 on its port"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].timeout == "3600s"
    error_message = "the cache service must allow a 60-minute request"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].deletion_protection == false
    error_message = "the cache service is stateless and must be replaceable"
  }
}

run "the_cache_environment_is_the_contract" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    # The required variables of the service's config.rs; the optional ones keep the service's defaults. The unit's organisation is
    # the one owner whose jobs may use the cache.
    condition = {
      for e in google_cloud_run_v2_service.cache[0].template[0].containers[0].env : e.name => e.value
      } == {
      CACHE_BUCKET               = "acme-runners-gh-cache"
      CACHE_BASE_URL             = "https://cache-123456789012.europe-west10.run.app"
      CACHE_REPOSITORY_OWNER_IDS = "7654321"
    }
    error_message = "the cache environment must be CACHE_BUCKET, the service's own deterministic URL as CACHE_BASE_URL and the organisation id as the one owner id"
  }

  assert {
    condition     = output.cache_url == "https://cache-123456789012.europe-west10.run.app"
    error_message = "the cache_url output must be the service's URL, for the controller to hand to the runners"
  }
}

run "the_cache_retention_sets_the_entries_rule" {
  command = plan

  variables {
    cache_image          = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
    cache_retention_days = 30
  }

  assert {
    condition = toset([
      for r in google_storage_bucket.cache[0].lifecycle_rule :
      "${join(",", one(r.condition).matches_prefix)} age=${coalesce(one(r.condition).age, "none")} custom=${coalesce(one(r.condition).days_since_custom_time, "none")}"
      ]) == toset([
      "uploads/ age=1 custom=none",
      "pending/ age=1 custom=none",
      "entries/ age=none custom=30",
    ])
    error_message = "cache_retention_days must set the entries/ rule's days since customTime and leave the other two rules alone"
  }
}

run "the_cache_ingress_can_be_opened_to_all" {
  command = plan

  variables {
    cache_image   = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
    cache_ingress = "all"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].ingress == "INGRESS_TRAFFIC_ALL"
    error_message = "cache_ingress = all must open the service to all traffic"
  }
}

run "the_controller_hands_the_runners_the_cache_url" {
  # The controller puts it in each runner's Batch job, and runner.sh points the runner's actions at it.
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    condition     = [for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "RUNNER_CACHE_SERVICE_URL"] == ["https://cache-123456789012.europe-west10.run.app"]
    error_message = "with the cache on the controller must get the cache service's URL as RUNNER_CACHE_SERVICE_URL"
  }

  assert {
    # One URL in two places: the service builds its upload URLs on CACHE_BASE_URL, and the runners call RUNNER_CACHE_SERVICE_URL.
    condition = (
      [for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "RUNNER_CACHE_SERVICE_URL"]
      == [for e in google_cloud_run_v2_service.cache[0].template[0].containers[0].env : e.value if e.name == "CACHE_BASE_URL"]
    )
    error_message = "the controller and the cache service must name the same URL"
  }
}

run "the_controller_has_no_cache_url_while_the_cache_is_off" {
  # Unset and not blank: the controller then leaves the runners on GitHub's cache, and an installation without the cache plans no
  # change to its controller.
  command = plan

  assert {
    condition     = !contains([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name], "RUNNER_CACHE_SERVICE_URL")
    error_message = "with the cache off the controller must not get RUNNER_CACHE_SERVICE_URL"
  }
}

run "a_large_organisation_id_is_written_in_decimal_to_both_services" {
  command = plan

  variables {
    cache_image   = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
    github_org_id = 12345678901234
  }

  assert {
    condition     = [for e in google_cloud_run_v2_service.cache[0].template[0].containers[0].env : e.value if e.name == "CACHE_REPOSITORY_OWNER_IDS"] == ["12345678901234"]
    error_message = "the organisation id must reach the cache service as plain decimal digits"
  }

  assert {
    condition     = [for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "GITHUB_ORG_ID"] == ["12345678901234"]
    error_message = "the organisation id must reach the controller as plain decimal digits"
  }
}
