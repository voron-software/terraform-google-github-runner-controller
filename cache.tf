# The cache service: a Cloud Run service that takes the place of GitHub's Actions cache for the unit's runners, and the bucket it
# keeps the entries in (github-actions-runner-controller docs/architecture/cache-service.md, "What the unit module provides").
# Everything here is in `batch_location`, the runners' region, so that a save never leaves Google's network and a restore is a read in
# the same region. On only while `cache_enabled` is true (variables.tf); off, nothing here exists.
#
# The controller gets the service's URL as RUNNER_CACHE_SERVICE_URL (cloudrun.tf) and hands it to each runner VM.
locals {
  # A local and not the resource's `name`, for the reason `controller_service` is one (sweep.tf): the service's own environment
  # holds its URL.
  cache_service = "cache"

  # The deterministic URL, as for the controller (sweep.tf): the service's `uri` and `urls` are known only after it exists, and
  # CACHE_BASE_URL is an input of that same service, so reading either would make the service depend on itself. Cloud Run serves
  # this form beside the hashed one, and the service only appends paths to it.
  cache_url = "https://${local.cache_service}-${data.google_project.this.number}.${var.batch_location}.run.app"

  cache_ingress = {
    internal = "INGRESS_TRAFFIC_INTERNAL_ONLY"
    all      = "INGRESS_TRAFFIC_ALL"
  }
}

# Bucket names are global, so the fixed name starts with the project id, which is globally unique and holds one unit. The service
# refuses a dotted name, which only a legacy domain-scoped project id (`example.com:project`) would give, and that is no valid bucket
# name anyway.
resource "google_storage_bucket" "cache" {
  count = var.cache_enabled ? 1 : 0

  name     = "${var.project_id}-gh-cache"
  project  = var.project_id
  location = var.batch_location

  # Compose, which the service uses to join an upload's blocks and to commit an entry, needs every source in Standard class.
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # A deleted block, reservation or evicted entry must stop billing at once, and nothing in the bucket is worth recovering: an entry
  # is rebuilt by the next save of its key.
  versioning {
    enabled = false
  }
  soft_delete_policy {
    retention_duration_seconds = 0
  }

  # Unlike the secrets (secrets.tf), which hold what a person added and no apply can bring back, the bucket holds a cache. Without
  # this, turning the cache off or replacing the bucket would fail for as long as any entry is younger than its eviction, which is
  # always while the cache is used.
  force_destroy = true

  # Eviction is these rules and no code in the service (docs/architecture/cache-service.md, "Eviction"). Abandoned uploads and
  # reservations go after a day. An entry goes `cache_retention_days` after its customTime, which the service sets at commit and
  # moves forward on a restore, so an entry goes when it has not been used for that many days.
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      matches_prefix = ["uploads/"]
      age            = 1
    }
  }
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      matches_prefix = ["pending/"]
      age            = 1
    }
  }
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      matches_prefix         = ["entries/"]
      days_since_custom_time = var.cache_retention_days
    }
  }
}

# The service's own identity, so that the bucket's rights go to it alone: the controller has no use for them, and the runner account,
# whose token every job can read, must never hold them.
resource "google_service_account" "cache" {
  count = var.cache_enabled ? 1 : 0

  account_id   = "cache-runtime"
  display_name = "Runner cache service runtime"
  project      = var.project_id
}

# objectUser and not objectAdmin: the service creates, reads, lists, composes, deletes and updates the metadata of objects, and never
# writes the bucket's IAM policy. On the bucket and not the project, so the account reaches no other bucket.
resource "google_storage_bucket_iam_member" "cache_objects" {
  count = var.cache_enabled ? 1 : 0

  bucket = google_storage_bucket.cache[0].name
  role   = "roles/storage.objectUser"
  member = google_service_account.cache[0].member
}

# The service signs its download URLs with IAM Credentials `signBlob` as its own account, so no key file exists, and an account
# does not hold signBlob on itself by default. On the account and not the project, which would let it sign as every account of the
# project, the deploy identity included.
#
# The one service account binding of the module, which the comment at the top of service-accounts.tf otherwise rules out: writing it
# needs `iam.serviceAccounts.setIamPolicy` on this account, which `roles/iam.serviceAccountAdmin` holds and the narrower custom role
# in docs/reference/deployer-requirements.md does not, so a deployer limited to that role cannot turn the cache on.
resource "google_service_account_iam_member" "cache_signs_as_itself" {
  count = var.cache_enabled ? 1 : 0

  service_account_id = google_service_account.cache[0].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = google_service_account.cache[0].member
}

# The names of the environment variables are the contract with github-actions-runner-controller (crates/cache/src/config.rs and the
# "Configuration" table of docs/architecture/cache-service.md there).
resource "google_cloud_run_v2_service" "cache" {
  count = var.cache_enabled ? 1 : 0

  name     = local.cache_service
  location = var.batch_location
  project  = var.project_id
  ingress  = local.cache_ingress[var.cache_ingress]

  # The runner VMs hold no Google identity of their own for the service, and an organisation's domain restricted sharing policy
  # rejects an `allUsers` invoker binding, as for the controller (cloudrun.tf). The service checks every request itself instead: a
  # cache RPC or a forwarded one by the job's runtime token, an upload by the secret its reservation handed out.
  invoker_iam_disabled = true

  # Stateless: everything is in the bucket, so protection would only block fixing a service that failed to start.
  deletion_protection = false

  template {
    service_account = google_service_account.cache[0].email

    # A save streams up to eight 64 MiB blocks at once, and an upload may run for many minutes.
    timeout = "3600s"

    # The second generation has the faster network the uploads stream over, and 512Mi below is its least memory.
    execution_environment = "EXECUTION_ENVIRONMENT_GEN2"

    # One instance at most, as for the controller, by the owner's decision and not for correctness: the bucket's preconditions keep
    # instances apart, and nothing in memory is more than a cache. The invoker check is off, so anyone who reaches the URL can make
    # Cloud Run start instances, and the count is what bounds what unwanted traffic can cost. Every request of every job saving at
    # once lands on the one instance, up to Cloud Run's 80 concurrent requests per instance (its default at 1 vCPU, left unset). A
    # saving job holds up to eight block PUTs at once, so about nine jobs save together before Cloud Run answers 429
    # (docs/architecture/cache-service.md, "Why these choices").
    scaling {
      min_instance_count = 0
      max_instance_count = 1
    }

    containers {
      # The controller's image holds this service too, and the argument names the one to run. An image from before it did ignores the
      # argument and starts as a controller, which stops at its first missing variable, so the revision never serves.
      image = local.controller_image
      args  = ["cache"]

      # h2c makes Cloud Run speak HTTP/2 to the container. Without it Cloud Run limits a request to 32 MiB, and every block is 64 MiB;
      # with it an HTTP/1.1 client's larger bodies reach the container whole (github-actions-runner-controller
      # docs/architecture/cache-service.md).
      ports {
        name           = "h2c"
        container_port = 8080
      }

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
        # CPU only while a request is in flight: the service does nothing outside one, by design, and the cache exists to cost little
        # while no job runs.
        cpu_idle          = true
        startup_cpu_boost = true
      }

      env {
        name  = "CACHE_BUCKET"
        value = google_storage_bucket.cache[0].name
      }
      env {
        name  = "CACHE_BASE_URL"
        value = local.cache_url
      }
      # The unit's organisation is the one owner whose jobs may use the cache: any workflow on github.com gets a validly signed
      # runtime token, and the service refuses one whose `repository_owner_id` is another.
      env {
        name  = "CACHE_REPOSITORY_OWNER_IDS"
        value = local.github_org_id
      }
      # The optional variables keep the service's defaults.
    }
  }

  # A revision that starts before its account can reach the bucket and sign answers its first requests with errors.
  depends_on = [
    google_storage_bucket_iam_member.cache_objects,
    google_service_account_iam_member.cache_signs_as_itself,
  ]
}
