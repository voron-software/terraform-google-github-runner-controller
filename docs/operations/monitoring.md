# Monitoring a unit

How to hear about a problem before somebody asks why a job is stuck. The module sets up no alert, because where alerts go is the
installation's choice. The controller and the cache service write structured logs to Cloud Logging, and everything below is read from
them, so any system that reads those logs will do. What to do about an alert is in [Troubleshooting](troubleshooting.md).

## What to watch

| Signal | Filter, besides `resource.type="cloud_run_revision"` | Means |
|---|---|---|
| The controller has stopped | No `jsonPayload.message="reconciled tier"` from the service `controller` for 30 minutes | No runner starts. The controller logs this line for every tier at least every five minutes, jobs or not. It stops when the service cannot start, Cloud Scheduler does not call it, or GitHub or Batch does not answer |
| Something failed | `severity>=ERROR` from `controller` or `cache` | `could not start a runner`, `runners of this tier keep failing before they boot`, `GitHub App private key rejected`, `webhook secret rejected` and the like. A short GitHub outage also causes a few, and the next run recovers by itself |
| Jobs wait for a VM | `jsonPayload.marker="runner_waiting_for_vm"` | A runner has waited longer than `runner_pending_warn_seconds`. Now and then is normal when many jobs start at once. Every day means that the quota or `max_runners` does not fit the load ([Quota](../reference/tiers.md#quota)) |

The first is the one to have if you have only one. The others cannot fire when the controller does not run.

Two things these logs do not show:

- **The image build.** It is a workflow on GitHub, which tells whoever last changed its schedule when it fails. While it fails, the
  runners keep booting the last good image, which ages.
- **The runner's version.** GitHub stops giving jobs to a runner that is too old, while the controller sees nothing wrong
  ([Upgrading](maintaining-a-unit.md#upgrading)).

## Setting it up in Cloud Monitoring

This goes into the unit's root, next to the module call. It needs the API `monitoring.googleapis.com`, and a deployer that holds
[`roles/monitoring.alertPolicyEditor`, `roles/monitoring.notificationChannelEditor` and `roles/logging.configWriter`](https://docs.cloud.google.com/logging/docs/access-control)
besides the roles the module needs.

```hcl
resource "google_monitoring_notification_channel" "runners" {
  project      = "acme-runners"
  display_name = "Runner operators"
  type         = "email"
  labels       = { email_address = "ci@example.com" }
}

resource "google_logging_metric" "reconciled" {
  project = "acme-runners"
  name    = "runner-controller-reconciled"
  filter  = <<-EOT
    resource.type="cloud_run_revision"
    resource.labels.service_name="controller"
    jsonPayload.message="reconciled tier"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_monitoring_alert_policy" "controller_stopped" {
  project               = "acme-runners"
  display_name          = "Runner controller has stopped"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.runners.id]

  conditions {
    display_name = "No tier reconciled for 30 minutes"
    condition_threshold {
      filter          = "resource.type=\"cloud_run_revision\" AND metric.type=\"logging.googleapis.com/user/${google_logging_metric.reconciled.name}\""
      comparison      = "COMPARISON_LT"
      threshold_value = 1
      duration        = "300s"
      # No data at all is what a stopped controller looks like.
      evaluation_missing_data = "EVALUATION_MISSING_DATA_ACTIVE"
      aggregations {
        alignment_period     = "1500s"
        per_series_aligner   = "ALIGN_SUM"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
}

resource "google_monitoring_alert_policy" "runner_logs" {
  for_each = {
    "Runner controller or cache error" = {
      filter = "resource.labels.service_name=(\"controller\" OR \"cache\") AND severity>=ERROR"
      every  = "3600s"
    }
    "Runners wait for a VM" = {
      filter = "resource.labels.service_name=\"controller\" AND jsonPayload.marker=\"runner_waiting_for_vm\""
      every  = "86400s"
    }
  }

  project               = "acme-runners"
  display_name          = each.key
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.runners.id]

  conditions {
    display_name = each.key
    condition_matched_log {
      filter = "resource.type=\"cloud_run_revision\" AND ${each.value.filter}"
    }
  }

  alert_strategy {
    # At most one message in this time, however many lines match.
    notification_rate_limit { period = each.value.every }
    auto_close = "86400s"
  }
}
```

Apply it while the controller runs, so that the first policy has data to start from. Then test that one: pause the sweep, wait half an
hour while no job runs, since a job's webhook also makes the controller log the line, and resume it:

```bash
gcloud scheduler jobs pause sweep-idle-runners --location europe-west3 --project acme-runners
gcloud scheduler jobs resume sweep-idle-runners --location europe-west3 --project acme-runners
```

In webhook mode jobs still get runners while the sweep is paused, though one whose first start failed may wait until it resumes, and an
idle runner may stay up longer. In scale set mode a job whose webhook was lost also waits until then.
