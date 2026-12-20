# Where every resource lives. The module is called from roots with their own provider configuration, so no resource may take its
# project or region from the provider: each names them. Runs against a mock google provider, which fills an attribute left to the
# provider with a random string, so a resource that relies on a default fails the comparison below. It checks only the resources it
# names, so checks/tests/module.rs fails on a resource of the module that is not named here.
mock_provider "google" {}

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
    gcp-large  = { machine_type = "e2-standard-4", boot_disk_gb = 40, max_runners = 1 }
  }
}

run "every_resource_names_its_project" {
  command = plan

  assert {
    condition = alltrue(concat(
      [
        google_service_account.controller_runtime.project == var.project_id,
        google_service_account.runner.project == var.project_id,
        google_service_account.sweep.project == var.project_id,
        google_cloud_run_v2_service.controller[0].project == var.project_id,
        google_cloud_scheduler_job.sweep[0].project == var.project_id,
        google_compute_firewall.deny_runner_ingress.project == var.project_id,
        data.google_project.this.project_id == var.project_id,
      ],
      [for k, d in data.google_secret_manager_secret_version.newest : d.project == var.project_id],
      [for k, r in google_project_iam_member.controller_runtime : r.project == var.project_id],
      [for k, r in google_project_iam_member.runner : r.project == var.project_id],
      [for k, r in google_secret_manager_secret.controller : r.project == var.project_id],
      [for k, r in google_secret_manager_secret_iam_member.controller_accessor : r.project == var.project_id],
      [for k, r in google_compute_instance_template.runner : r.project == var.project_id],
      [for k, r in google_cloud_tasks_queue.waiting : r.project == var.project_id],
      [google_cloud_tasks_queue.wakeups.project == var.project_id],
    ))
    error_message = "every resource must set its project to project_id and not leave it to the provider"
  }
}

run "every_regional_resource_names_its_region" {
  command = plan

  assert {
    # The controller and its scheduler job are in `location`: the sweep's audience is made from the service's region.
    condition     = google_cloud_run_v2_service.controller[0].location == var.location && google_cloud_scheduler_job.sweep[0].region == var.location
    error_message = "the controller and the scheduler job must be in location"
  }

  # The instance templates are exempt, and have no assertion: a template is a global resource, and the provider reads its `region`
  # back from the subnetwork in its network interface, never from the provider's configuration. The subnetwork is a full path in
  # batch_location (tests/templates.tftest.hcl), so the region does not depend on the caller. Setting `region` as well would be a
  # forces-new value to keep equal to what the provider records (instance-templates.tf).
}

# The cache service (cache.tf) is off by default, so its resources are placed only in a plan that turns it on. They are in
# batch_location, next to the runner VMs, and not in location with the controller.
run "the_cache_names_its_project_and_the_runners_region" {
  command = plan

  variables {
    cache_image = "europe-west10-docker.pkg.dev/acme-runners/cloudrun/cache:v0.1.0"
  }

  assert {
    condition = alltrue([
      google_service_account.cache[0].project == var.project_id,
      google_storage_bucket.cache[0].project == var.project_id,
      google_cloud_run_v2_service.cache[0].project == var.project_id,
    ])
    error_message = "every cache resource must set its project to project_id"
  }

  assert {
    # The two bindings take their project from the bucket and the account they are on, which are checked above.
    condition     = google_storage_bucket_iam_member.cache_objects[0].bucket == google_storage_bucket.cache[0].name && startswith(google_service_account_iam_member.cache_signs_as_itself[0].service_account_id, "projects/${var.project_id}/")
    error_message = "the cache bindings must be on the unit's own bucket and account"
  }

  assert {
    condition     = lower(google_storage_bucket.cache[0].location) == var.batch_location && google_cloud_run_v2_service.cache[0].location == var.batch_location
    error_message = "the cache bucket and service must be in batch_location"
  }
}

run "the_ghcr_repository_names_its_project_and_the_controllers_region" {
  command = plan

  variables {
    controller_image = "ghcr.io/acme-org/controller:v0.1.0"
  }

  assert {
    condition     = google_artifact_registry_repository.ghcr[0].project == var.project_id && google_artifact_registry_repository.ghcr[0].location == var.location
    error_message = "the remote repository must set its project to project_id and its region to location"
  }
}
