# The controller side of github-actions-runner-controller docs/architecture/overview.md: the Cloud Run service, its environment (the contract with github-actions-runner-controller), its identity and
# its secrets. Runs against a mock google provider (no credentials).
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

# The templates' names are generated at apply (name_prefix), so a plan leaves them unknown, and RUNNER_TIERS is made from them.
# tests/templates.tftest.hcl says what the override cannot show.
override_resource {
  target = google_compute_instance_template.runner
  values = {
    name = "gh-tier-test-20261108120000000000000001"
  }
}

# The remote repository's address, which a plan leaves unknown and the services' image is made from (registry.tf).
override_resource {
  target = google_artifact_registry_repository.ghcr
  values = {
    registry_uri = "europe-west3-docker.pkg.dev/acme-runners/ghcr"
  }
}

# The project number of acme-runners, which the controller's deterministic URL is made from.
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
  github_app_id              = 1234567
  github_app_installation_id = 89012345
  github_runner_group_id     = 3
  controller_image           = "europe-west3-docker.pkg.dev/acme-runners/cloudrun/controller:v0.1.0"
  # The environment checks below start from the unset state; the run that needs an image sets one itself.
  boot_baked_image = false
  runner_tiers = {
    gcp-medium = { machine_type = "e2-standard-2", boot_disk_gb = 20, max_runners = 1 }
    gcp-large  = { machine_type = "e2-standard-4", boot_disk_gb = 40, max_runners = 1 }
  }
}

run "controller_environment_is_the_contract" {
  command = plan

  assert {
    condition = {
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name => e.value if length(e.value_source) == 0 && e.name != "RUNNER_PENDING_WARN_SECONDS"
      } == {
      CONTROLLER_MODE            = "scale-set"
      TASKS_LOCATION             = "europe-west3"
      GITHUB_APP_ID              = "1234567"
      GITHUB_APP_INSTALLATION_ID = "89012345"
      GITHUB_ORG_ID              = "7654321"
      GITHUB_RUNNER_GROUP_ID     = "3"
      GCP_PROJECT                = "acme-runners"
      BATCH_LOCATION             = "europe-west10"
      RUNNER_SERVICE_ACCOUNT     = "runner@acme-runners.iam.gserviceaccount.com"
      RUNNER_TIERS               = "{\"gcp-large\":{\"boot_disk_gb\":40,\"instance_template\":\"projects/acme-runners/global/instanceTemplates/gh-tier-test-20261108120000000000000001\",\"machine_type\":\"e2-standard-4\",\"max_runners\":1},\"gcp-medium\":{\"boot_disk_gb\":20,\"instance_template\":\"projects/acme-runners/global/instanceTemplates/gh-tier-test-20261108120000000000000001\",\"machine_type\":\"e2-standard-2\",\"max_runners\":1}}"
      RUNNER_MAX_RUN_SECONDS     = "21600"
      SWEEP_AUDIENCE             = "https://controller-123456789012.europe-west3.run.app"
      SWEEP_CALLER               = "controller-sweep@acme-runners.iam.gserviceaccount.com"
      SWEEP_GRACE_SECONDS        = "90"
      SCALESET_POLL_TIMEOUT_MS   = "1000"
    }
    error_message = "the plain environment must be exactly the variables github-actions-runner-controller docs/reference/configuration.md lists"
  }

  assert {
    # RUNNER_TIERS replaces the single label and machine type; a leftover would be a setting that does nothing.
    condition     = length(setintersection(toset([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name]), toset(["RUNNER_LABEL", "RUNNER_MACHINE_TYPE"]))) == 0
    error_message = "the environment must not carry RUNNER_LABEL or RUNNER_MACHINE_TYPE, which RUNNER_TIERS replaced"
  }

  assert {
    # The JSON the controller reads has to say what the variable says, tier for tier, not only look right as a string. The instance
    # templates are checked in tests/templates.tftest.hcl.
    condition = { for label, tier in jsondecode([
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "RUNNER_TIERS"
    ][0]) : label => { machine_type = tier.machine_type, boot_disk_gb = tier.boot_disk_gb, max_runners = tier.max_runners } } == { for label, tier in var.runner_tiers : label => { machine_type = tier.machine_type, boot_disk_gb = tier.boot_disk_gb, max_runners = tier.max_runners } }
    error_message = "RUNNER_TIERS must carry every tier of runner_tiers with its machine type, disk size and maximum"
  }

  assert {
    # The controller reads no zone and no single template, because Batch places the VMs and each tier names its own template; a
    # setting here would do nothing.
    condition     = length(setintersection(toset([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name]), toset(["GCP_ZONE", "RUNNER_INSTANCE_TEMPLATE"]))) == 0
    error_message = "the environment must not carry GCP_ZONE or RUNNER_INSTANCE_TEMPLATE, which the controller does not read (github-actions-runner-controller docs/reference/configuration.md)"
  }
}

run "controller_boots_the_stock_image_unless_told_otherwise" {
  command = plan

  assert {
    # Unset, not blank: the controller falls back to its built-in Ubuntu family, which is the state to return to if the baked image
    # is ever the problem (docs/architecture/runner-image.md).
    condition     = !contains([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name], "RUNNER_BOOT_IMAGE")
    error_message = "with boot_baked_image false the service must not carry RUNNER_BOOT_IMAGE"
  }
}

run "controller_boots_the_image_it_is_given" {
  command = plan

  variables {
    boot_baked_image = true
  }

  assert {
    condition = {
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name => e.value if length(e.value_source) == 0 && e.name == "RUNNER_BOOT_IMAGE"
    } == { RUNNER_BOOT_IMAGE = "projects/acme-runners/global/images/family/gh-runner" }
    error_message = "boot_baked_image must reach the controller as RUNNER_BOOT_IMAGE"
  }

  assert {
    # Adding the variable must not disturb the rest of the contract.
    condition = {
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name => e.value if length(e.value_source) == 0 && e.name != "RUNNER_BOOT_IMAGE" && e.name != "RUNNER_PENDING_WARN_SECONDS"
      } == {
      CONTROLLER_MODE            = "scale-set"
      TASKS_LOCATION             = "europe-west3"
      GITHUB_APP_ID              = "1234567"
      GITHUB_APP_INSTALLATION_ID = "89012345"
      GITHUB_ORG_ID              = "7654321"
      GITHUB_RUNNER_GROUP_ID     = "3"
      GCP_PROJECT                = "acme-runners"
      BATCH_LOCATION             = "europe-west10"
      RUNNER_SERVICE_ACCOUNT     = "runner@acme-runners.iam.gserviceaccount.com"
      RUNNER_TIERS               = "{\"gcp-large\":{\"boot_disk_gb\":40,\"instance_template\":\"projects/acme-runners/global/instanceTemplates/gh-tier-test-20261108120000000000000001\",\"machine_type\":\"e2-standard-4\",\"max_runners\":1},\"gcp-medium\":{\"boot_disk_gb\":20,\"instance_template\":\"projects/acme-runners/global/instanceTemplates/gh-tier-test-20261108120000000000000001\",\"machine_type\":\"e2-standard-2\",\"max_runners\":1}}"
      RUNNER_MAX_RUN_SECONDS     = "21600"
      SWEEP_AUDIENCE             = "https://controller-123456789012.europe-west3.run.app"
      SWEEP_CALLER               = "controller-sweep@acme-runners.iam.gserviceaccount.com"
      SWEEP_GRACE_SECONDS        = "90"
      SCALESET_POLL_TIMEOUT_MS   = "1000"
    }
    error_message = "setting boot_baked_image must change no other variable"
  }
}

run "controller_secrets_come_from_secret_manager" {
  command = plan

  assert {
    condition = {
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name => one(one(e.value_source).secret_key_ref).secret if length(e.value_source) == 1
      } == {
      GITHUB_APP_PRIVATE_KEY = "github-app-private-key"
      GITHUB_WEBHOOK_SECRET  = "github-webhook-secret"
    }
    error_message = "the private key and the webhook secret must be env vars read from their Secret Manager secrets"
  }

  assert {
    # The version is the number of the secret's newest version (secrets.tf), so that adding a version changes the revision's template
    # and rolls the service. A plan cannot show it: the data source depends on the secrets, which a first plan creates, so the read is
    # deferred and the number is unknown here (and an apply cannot be run, because `prevent_destroy` on the secrets fails the test's
    # clean-up). So this assertion reads what the file says, and the plan of the first apply after a rotation shows the number.
    condition     = !strcontains(file("${path.module}/cloudrun.tf"), "\"latest\"") && strcontains(file("${path.module}/cloudrun.tf"), "version = data.google_secret_manager_secret_version.newest[env.key].version")
    error_message = "the secrets must be pinned to the numbered newest version and never to `latest`: only a change of the template starts a new revision, and a running instance keeps the value it started with"
  }

  assert {
    # A destroyed newest version would be pinned and the revision that names it would not start, so the read refuses one. Like the
    # number, the check cannot be evaluated in a plan, and an apply cannot be run (`prevent_destroy` fails the clean-up), so this
    # reads the file. It was shown to fire with an apply-mode run that overrode the data source's destroy_time.
    condition     = strcontains(file("${path.module}/secrets.tf"), "condition     = self.destroy_time == null || self.destroy_time == \"\"")
    error_message = "the read of each secret's newest version must fail when that version is destroyed"
  }

  assert {
    # A payload read would put the key in the state, and the deploy identity may be forbidden to read one.
    condition     = alltrue([for k, d in data.google_secret_manager_secret_version.newest : d.fetch_secret_data == false && d.secret == google_secret_manager_secret.controller[k].secret_id])
    error_message = "the newest version of each secret is read as metadata only, and for the secret the controller reads"
  }

  assert {
    condition     = alltrue([for k, b in google_secret_manager_secret_iam_member.controller_accessor : b.role == "roles/secretmanager.secretAccessor" && b.member == google_service_account.controller_runtime.member])
    error_message = "only the controller account reads the secrets, as secretAccessor"
  }

  assert {
    # No secret version resource exists by design (humans add every version, see secrets.tf), so only the bindings are counted.
    condition     = length(google_secret_manager_secret_iam_member.controller_accessor) == 2
    error_message = "both secrets need an accessor binding"
  }
}

run "controller_runs_the_image_it_is_given" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].containers[0].image == var.controller_image
    error_message = "the service must run exactly controller_image: nothing else rolls an image out"
  }

  assert {
    condition     = length(google_cloud_run_v2_service.controller[0].template[0].containers) == 1
    error_message = "the service has one container, the controller"
  }
}

run "controller_runs_a_digest_when_given_one" {
  command = plan

  variables {
    controller_image = "europe-west3-docker.pkg.dev/acme-runners/cloudrun/controller@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].containers[0].image == "europe-west3-docker.pkg.dev/acme-runners/cloudrun/controller@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    error_message = "a digest must reach the service as given"
  }
}

run "an_image_outside_ghcr_creates_no_repository" {
  command = plan

  assert {
    condition     = length(google_artifact_registry_repository.ghcr) == 0
    error_message = "an image Cloud Run can pull as it is needs no remote repository"
  }
}

run "a_ghcr_image_is_pulled_through_a_remote_repository_with_its_pin" {
  command = plan

  variables {
    controller_image = "ghcr.io/acme-org/controller:v0.1.0@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].containers[0].image == "europe-west3-docker.pkg.dev/acme-runners/ghcr/acme-org/controller:v0.1.0@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    error_message = "a ghcr.io image must be pulled through the unit's remote repository, under the same path and pin"
  }

  assert {
    condition = (
      length(google_artifact_registry_repository.ghcr) == 1
      && google_artifact_registry_repository.ghcr[0].mode == "REMOTE_REPOSITORY"
      && google_artifact_registry_repository.ghcr[0].format == "DOCKER"
      && google_artifact_registry_repository.ghcr[0].location == var.location
      && google_artifact_registry_repository.ghcr[0].remote_repository_config[0].docker_repository[0].custom_repository[0].uri == "https://ghcr.io"
    )
    error_message = "the remote repository must be a Docker pull-through of ghcr.io in the controller's region"
  }
}

run "a_ghcr_cache_image_uses_the_same_repository" {
  command = plan

  variables {
    controller_image = "ghcr.io/acme-org/controller:v0.1.0"
    cache_image      = "ghcr.io/acme-org/cache:v0.1.0"
  }

  assert {
    condition     = google_cloud_run_v2_service.cache[0].template[0].containers[0].image == "europe-west3-docker.pkg.dev/acme-runners/ghcr/acme-org/cache:v0.1.0"
    error_message = "a ghcr.io cache image must be pulled through the same remote repository"
  }

  assert {
    condition     = length(google_artifact_registry_repository.ghcr) == 1
    error_message = "one repository serves both images"
  }
}

run "controller_has_nothing_that_hides_a_change_made_outside" {
  # Nothing but an apply changes the service, so the module ignores no change. A lifecycle block that ignored the image or the
  # client stamps would hide a deploy made with gcloud over this configuration. A test cannot read a lifecycle block, so this reads
  # the file.
  command = plan

  assert {
    condition     = !strcontains(file("${path.module}/cloudrun.tf"), "ignore_changes")
    error_message = "cloudrun.tf must not ignore_changes: the controller image is controller_image, and an apply is the only thing that changes the service"
  }

  assert {
    # The placeholder of the old CI deploy. The service is created with the image it will run.
    condition     = !strcontains(file("${path.module}/cloudrun.tf"), "cloudrun/container/hello")
    error_message = "cloudrun.tf must not carry a placeholder image"
  }
}

run "controller_service_shape" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.controller[0].invoker_iam_disabled == true
    error_message = "GitHub cannot present Google credentials, so the invoker check must be off"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].scaling[0].min_instance_count == 0 && google_cloud_run_v2_service.controller[0].template[0].scaling[0].max_instance_count == 1
    error_message = "the controller must scale to zero and cap at one instance"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].containers[0].resources[0].limits == tomap({ cpu = "1", memory = "256Mi" })
    error_message = "the controller must get 1 vCPU and 256Mi"
  }

  assert {
    # Cloud Run rejects less than 512Mi with CPU always allocated, so 256Mi needs request-based CPU.
    condition     = google_cloud_run_v2_service.controller[0].template[0].containers[0].resources[0].cpu_idle == true && google_cloud_run_v2_service.controller[0].template[0].containers[0].resources[0].startup_cpu_boost == true
    error_message = "the controller must bill CPU only during requests, and boost CPU at startup"
  }

  assert {
    # Less than 512Mi is allowed only on the first generation.
    condition     = google_cloud_run_v2_service.controller[0].template[0].execution_environment == "EXECUTION_ENVIRONMENT_GEN1"
    error_message = "the controller must run on the first execution environment, which allows 256Mi"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].template[0].service_account == google_service_account.controller_runtime.email
    error_message = "the controller must run as controller-runtime"
  }

  assert {
    condition     = google_cloud_run_v2_service.controller[0].ingress == "INGRESS_TRAFFIC_ALL"
    error_message = "GitHub reaches the controller over the public internet"
  }
}

run "controller_project_roles_are_grantable" {
  command = plan

  assert {
    # A deployer may be limited to granting exactly eight project roles (metadata.yaml); these six are the controller's. Any other
    # role makes the apply fail. compute.viewer is what Batch requires to submit a job that uses an instance template; the three
    # cloudtasks roles are webhook mode's (tasks.tf).
    condition     = toset([for k, b in google_project_iam_member.controller_runtime : b.role]) == toset(["roles/batch.jobsEditor", "roles/iam.serviceAccountUser", "roles/compute.viewer", "roles/cloudtasks.enqueuer", "roles/cloudtasks.taskDeleter", "roles/cloudtasks.viewer"]) && length(google_project_iam_member.controller_runtime) == 6
    error_message = "controller-runtime must hold exactly roles/batch.jobsEditor, roles/iam.serviceAccountUser, roles/compute.viewer and the three cloudtasks roles"
  }

  assert {
    # Unconditional, because IAM conditions cannot target service accounts; service-accounts.tf records the accepted risk. A
    # condition here would never match and every Batch submit would fail with a 403.
    condition     = alltrue([for k, b in google_project_iam_member.controller_runtime : b.member == google_service_account.controller_runtime.member && length(b.condition) == 0])
    error_message = "the project roles belong to controller-runtime and are unconditional"
  }

  assert {
    # The eight roles together are the deployer's grantable roles; any role outside them fails the apply.
    condition = setunion(
      toset([for k, b in google_project_iam_member.controller_runtime : b.role]),
      toset([for k, b in google_project_iam_member.runner : b.role]),
      ) == toset([
        "roles/batch.jobsEditor", "roles/iam.serviceAccountUser", "roles/compute.viewer",
        "roles/cloudtasks.enqueuer", "roles/cloudtasks.taskDeleter", "roles/cloudtasks.viewer",
        "roles/batch.agentReporter", "roles/logging.logWriter",
    ])
    error_message = "the project roles in the module must be exactly the eight a limited deployer may grant (grantable-project-roles in metadata.yaml)"
  }
}

run "webhook_url_points_at_the_webhook_path" {
  command = plan

  assert {
    condition     = endswith(output.webhook_url, "/webhook")
    error_message = "the webhook URL must end in the controller's /webhook endpoint"
  }
}

run "sweep_scheduler_calls_the_controller_as_its_own_account" {
  command = plan

  assert {
    condition     = google_cloud_scheduler_job.sweep[0].schedule == "*/5 * * * *" && google_cloud_scheduler_job.sweep[0].region == "europe-west3"
    error_message = "the sweep must run every five minutes (github-actions-runner-controller docs/architecture/reconcile.md), in the controller's region"
  }

  assert {
    condition     = one(google_cloud_scheduler_job.sweep[0].http_target).http_method == "POST" && one(google_cloud_scheduler_job.sweep[0].http_target).uri == "https://controller-123456789012.europe-west3.run.app/sweep"
    error_message = "the scheduler must POST to the controller's /sweep"
  }

  assert {
    # The controller takes no input on /sweep and refuses a body.
    condition     = one(google_cloud_scheduler_job.sweep[0].http_target).body == null
    error_message = "the scheduler must send no body"
  }

  assert {
    condition     = one(one(google_cloud_scheduler_job.sweep[0].http_target).oidc_token).service_account_email == google_service_account.sweep.email && length(one(google_cloud_scheduler_job.sweep[0].http_target).oauth_token) == 0
    error_message = "the scheduler must send an OIDC ID token of the sweep account, and no OAuth token"
  }

  assert {
    # The controller compares the token's audience and email with its own environment, so the two sides must agree exactly.
    condition = {
      audience = one(one(google_cloud_scheduler_job.sweep[0].http_target).oidc_token).audience
      email    = one(one(google_cloud_scheduler_job.sweep[0].http_target).oidc_token).service_account_email
      } == {
      audience = one([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "SWEEP_AUDIENCE"])
      email    = one([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "SWEEP_CALLER"])
    }
    error_message = "the token the scheduler sends must be the one the controller accepts: the same audience and account"
  }

  assert {
    condition     = google_cloud_scheduler_job.sweep[0].attempt_deadline == "60s" && one(google_cloud_scheduler_job.sweep[0].retry_config).retry_count == 0
    error_message = "a sweep gets a minute and no retry, because the next one is five minutes away"
  }

  assert {
    # The URL the audience is made of must be the service's: its name, the project number and its region.
    condition     = startswith(one(one(google_cloud_scheduler_job.sweep[0].http_target).oidc_token).audience, "https://${google_cloud_run_v2_service.controller[0].name}-") && endswith(one(one(google_cloud_scheduler_job.sweep[0].http_target).oidc_token).audience, ".${google_cloud_run_v2_service.controller[0].location}.run.app")
    error_message = "the audience must be the controller service's deterministic URL"
  }
}

run "sweep_account_holds_no_role" {
  command = plan

  assert {
    # Cloud Run's invoker check is off, so the account needs nothing. The module has no other IAM resource than these three (AGENTS.md),
    # so none of them naming the account means it holds no role that the module grants.
    condition = !contains(concat(
      [for k, b in google_project_iam_member.controller_runtime : b.member],
      [for k, b in google_project_iam_member.runner : b.member],
      [for k, b in google_secret_manager_secret_iam_member.controller_accessor : b.member],
    ), google_service_account.sweep.member)
    error_message = "the sweep account must hold no role"
  }
}

run "sweep_grace_reaches_the_controller" {
  command = plan

  variables {
    sweep_grace_seconds = 240
  }

  assert {
    condition     = one([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "SWEEP_GRACE_SECONDS"]) == "240"
    error_message = "sweep_grace_seconds must reach the controller as SWEEP_GRACE_SECONDS"
  }
}

run "a_null_setting_takes_the_default" {
  # A root that wraps this module passes its own unset variables, which are null, and must get what the module would have used
  # unset, not a controller environment variable with no value.
  command = plan

  variables {
    runner_max_run_seconds      = null
    sweep_grace_seconds         = null
    scaleset_poll_timeout_ms    = null
    runner_pending_warn_seconds = null
  }

  assert {
    condition = {
      for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.name => e.value if contains(["RUNNER_MAX_RUN_SECONDS", "SWEEP_GRACE_SECONDS", "SCALESET_POLL_TIMEOUT_MS", "RUNNER_PENDING_WARN_SECONDS"], e.name)
      } == {
      RUNNER_MAX_RUN_SECONDS      = "21600"
      SWEEP_GRACE_SECONDS         = "90"
      SCALESET_POLL_TIMEOUT_MS    = "1000"
      RUNNER_PENDING_WARN_SECONDS = "300"
    }
    error_message = "a null runner_max_run_seconds, sweep_grace_seconds, scaleset_poll_timeout_ms or runner_pending_warn_seconds must fall back to the default"
  }
}

run "the_pending_warning_limit_is_in_the_environment_with_its_default" {
  # Not in the exact lists above, which would need every line of them realigned for a key longer than any there.
  command = plan

  assert {
    condition     = one([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "RUNNER_PENDING_WARN_SECONDS"]) == "300"
    error_message = "the environment must hold RUNNER_PENDING_WARN_SECONDS at 300 by default"
  }
}

run "the_pending_warning_limit_reaches_the_controller" {
  command = plan

  variables {
    runner_pending_warn_seconds = 600
  }

  assert {
    condition     = one([for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "RUNNER_PENDING_WARN_SECONDS"]) == "600"
    error_message = "runner_pending_warn_seconds must reach the controller as RUNNER_PENDING_WARN_SECONDS"
  }
}

run "webhook_mode_reaches_the_controller" {
  command = plan

  variables {
    controller_mode = "webhook"
  }

  assert {
    condition     = [for e in google_cloud_run_v2_service.controller[0].template[0].containers[0].env : e.value if e.name == "CONTROLLER_MODE"] == ["webhook"]
    error_message = "controller_mode must reach the controller as CONTROLLER_MODE"
  }
}

run "an_unknown_mode_is_refused" {
  command = plan

  variables {
    controller_mode = "scaleset"
  }

  expect_failures = [var.controller_mode]
}

run "every_tier_has_a_paused_waiting_queue_and_the_unit_one_wake_up_queue" {
  command = plan

  assert {
    # The names are the controller's (crates/controller/src/tasks.rs in github-actions-runner-controller).
    condition     = toset([for k, q in google_cloud_tasks_queue.waiting : q.name]) == toset(["waiting-gcp-medium", "waiting-gcp-large"])
    error_message = "each tier must have a queue waiting-<tier>"
  }

  assert {
    # A record must never be delivered: its queue is paused.
    condition     = alltrue([for k, q in google_cloud_tasks_queue.waiting : q.desired_state == "PAUSED"])
    error_message = "the waiting queues must be paused"
  }

  assert {
    condition     = google_cloud_tasks_queue.wakeups.name == "wakeups" && google_cloud_tasks_queue.wakeups.desired_state != "PAUSED"
    error_message = "the wake-up queue must be named wakeups and run"
  }

  assert {
    # The controller is told the queues' location as TASKS_LOCATION, which is `location`.
    condition     = alltrue([for k, q in google_cloud_tasks_queue.waiting : q.location == var.location]) && google_cloud_tasks_queue.wakeups.location == var.location
    error_message = "the queues must be in location"
  }
}
