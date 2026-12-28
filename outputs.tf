output "webhook_url" {
  description = "Webhook URL to configure in the GitHub App."
  # The URL is the service's deterministic one (sweep.tf), so it is known before the controller is on, which is when the GitHub
  # App is created.
  value = "${local.controller_url}/webhook"
}

output "controller_service_account" {
  value = google_service_account.controller_runtime.email
}

output "runner_service_account" {
  value = google_service_account.runner.email
}

# What the unit's image build (image/action.yml) and its installation need to name the image the templates boot.
output "image_family" {
  description = "The Compute Engine image family this unit's runner VMs boot when `boot_baked_image` is true, in the unit's project."
  value       = local.image_family
}

# The base URL the runners give their actions as the results URL (github-actions-runner-controller docs/architecture/cache-service.md,
# "The parts"), which the module already passes to the controller (cloudrun.tf). For checking a unit by hand. The deterministic URL
# (cache.tf), so it is known at plan.
output "cache_url" {
  description = "URL of the cache service, `https://cache-<project number>.<batch_location>.run.app`, or null while `cache_enabled` is false."
  value       = var.cache_enabled ? local.cache_url : null
}
