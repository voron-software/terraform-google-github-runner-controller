# Images on ghcr.io, pulled through a remote repository in the unit's project. Cloud Run pulls only from Artifact Registry and
# Docker Hub ([Deploying container images](https://cloud.google.com/run/docs/deploying)), so a `controller_image` or `cache_image`
# on ghcr.io is rewritten to the same path in this repository, which fetches it from ghcr.io on the first pull and keeps it. The
# pin, tag or digest, is kept as written, so the service runs the same bits it would pull from ghcr.io. An image anywhere else is
# used as it is, and no repository is created (docs/architecture/deployment-units.md#where-the-images-come-from).
locals {
  ghcr_host = "ghcr.io/"

  # `coalesce` because a condition does not stop at a false `!= null`, and startswith() refuses null.
  controller_on_ghcr = startswith(var.controller_image, local.ghcr_host)
  cache_on_ghcr      = startswith(coalesce(var.cache_image, "-"), local.ghcr_host)
  ghcr_mirror        = local.controller_on_ghcr || local.cache_on_ghcr

  # From the repository's own attribute, so that each service waits for the repository.
  ghcr_registry = one(google_artifact_registry_repository.ghcr[*].registry_uri)

  controller_image = local.controller_on_ghcr ? "${local.ghcr_registry}/${trimprefix(var.controller_image, local.ghcr_host)}" : var.controller_image
  cache_image      = local.cache_on_ghcr ? "${local.ghcr_registry}/${trimprefix(var.cache_image, local.ghcr_host)}" : var.cache_image
}

resource "google_artifact_registry_repository" "ghcr" {
  count = local.ghcr_mirror ? 1 : 0

  project       = var.project_id
  location      = var.location
  repository_id = "ghcr"
  description   = "Pull-through copy of ghcr.io for the images the controller module runs."
  format        = "DOCKER"
  mode          = "REMOTE_REPOSITORY"

  remote_repository_config {
    description = "ghcr.io, anonymous: only public images can be pulled."
    docker_repository {
      custom_repository {
        uri = "https://ghcr.io"
      }
    }
  }
}
