# Troubleshooting

What to read when a job does not get a runner. The commands use the example unit of
[Installing a unit](../guides/installing-a-unit.md): the project `acme-runners`, `location` `europe-west3` and `batch_location`
`europe-west10`.

A job passes four stages, and each leaves a trace: GitHub delivers a webhook, the controller plans the tier, Batch creates a VM, and
the runner on it takes the job. Start at the first.

## Was the webhook delivered?

Open the GitHub App's settings, "Advanced", "Recent Deliveries", and find the job's `workflow_job` delivery with the action `queued`.

| Delivery | Meaning |
|---|---|
| None | The App is not installed on the repository, its webhook is inactive, or it is not subscribed to `workflow_job` |
| `200` | The controller ran the tier. Go on to the next section |
| `204` | The controller ignored the job. Its log line `ignored workflow_job` gives the `reason`: `labels do not match` (`runs-on` names no tier, or also a label no runner has), `more than one tier label`, `installation mismatch` (`github_app_installation_id` is another installation's), or `action not handled`, which is normal |
| `401` | The App's webhook secret differs from the newest version of `github-webhook-secret` that an apply has pinned |
| `502` | The controller could not list the Batch jobs, or in webhook mode could not record the job. The log has an `ERROR` line |
| `503` | The webhook secret is `unset` or shorter than 16 characters |
| Timed out | GitHub waits 10 seconds. The controller may still have finished its run, so read its log |

GitHub does not redeliver a failed delivery by itself
([Handling failed webhook deliveries](https://docs.github.com/en/webhooks/using-webhooks/handling-failed-webhook-deliveries)).
Redeliver it from the same page once the cause is fixed.

## What did the controller plan?

The controller reconciles a tier on each of its webhooks, and every tier every five minutes. Each run logs one `reconciled tier`
line per tier:

```bash
gcloud logging read 'resource.labels.service_name="controller" AND jsonPayload.message="reconciled tier" AND jsonPayload.tier="gcp-small"' \
  --project acme-runners --freshness=1h --limit=20 \
  --format='table(timestamp,jsonPayload.waiting,jsonPayload.assigned,jsonPayload.stranded,jsonPayload.desired,jsonPayload.live,jsonPayload.started,jsonPayload.errors)'
```

Warnings and errors, which say why a run did less than it planned:

```bash
gcloud logging read 'resource.labels.service_name="controller" AND severity>=WARNING' \
  --project acme-runners --freshness=1h --limit=20 --format='table(timestamp,severity,jsonPayload.tier,jsonPayload.message)'
```

| The line says | Meaning |
|---|---|
| Webhook mode, `waiting` is `0` while the job is queued | The controller has no record of the job. Its `queued` delivery was lost, refused or ignored: see above, and redeliver it |
| Webhook mode, `waiting` is empty | The waiting list could not be read. The `ERROR` line `could not read the tier's waiting list` says why, and the controller tries again within two minutes |
| Scale set mode, `assigned` is `0` while the job is queued | GitHub has not assigned the job to the tier. `runs-on` must be the tier label alone, without `self-hosted`, and the repository must be in the runner group. A re-run keeps the old `runs-on`, so start a new run after changing it |
| Scale set mode, `stranded` is above `0` | GitHub never assigned a job that fits the tier. The controller keeps one runner up, which takes the job. If this happens often, use `controller_mode = "webhook"` ([Installing a unit](../guides/installing-a-unit.md#before-you-start)) |
| `desired` is above `live`, and `started` is `0` | Look for `could not start a runner`, or `runners of this tier keep failing before they boot` ([below](#runners-keep-failing-before-they-boot)) |
| `desired` equals `live` | The tier has the runners it wants, up to its `max_runners`. Go on to Batch |
| No line for the tier | The controller is not running, or the run failed before it planned. Read the errors |

In webhook mode the waiting list itself is a paused Cloud Tasks queue, one task per waiting job:

```bash
gcloud tasks list --queue=waiting-gcp-small --location=europe-west3 --project=acme-runners \
  --format='table(name.basename(),createTime,httpRequest.url)'
```

Leave the queue paused. A record that outlives its job costs one idle runner until a sweep checks it, ten minutes later or more.

## Did Batch create the VM?

Every runner is one Batch job, named `runner-<tier>-<16 hex digits>`:

```bash
gcloud batch jobs list --location europe-west10 --project acme-runners \
  --filter='labels.gh-tier=gcp-small' --format='table(name.basename(),status.state,createTime)'
gcloud batch jobs describe <job> --location europe-west10 --project acme-runners --format='yaml(uid,status)'
```

A job that stays `QUEUED` or `SCHEDULED` has no VM yet. Batch does not fail it for lack of quota or Spot capacity, it keeps trying.
After `runner_pending_warn_seconds` the controller logs a warning whose `marker` is `runner_waiting_for_vm`. One to three minutes is
normal. Beyond that:

1. Read `status.statusEvents` in the output above.
2. Compare the quotas' `usage` and `limit` with the commands in [Before you start](../guides/installing-a-unit.md#before-you-start).
   `IN_USE_ADDRESSES` and `CPUS_ALL_REGIONS` usually bind first. Raise them, or lower the tiers' `max_runners` so that their
   sum fits ([Quota](../reference/tiers.md#quota)).
3. With quota to spare, Spot capacity is short in `batch_location`. Try another `machine_type` for the tier, or wait.

## Runners keep failing before they boot

`runners of this tier keep failing before they boot` means that three of the tier's Batch jobs failed without their VM ever running,
within 30 minutes. The tier starts no more until those failures are 30 minutes old. The failed jobs are kept that long, so read why:

```bash
gcloud batch jobs list --location europe-west10 --project acme-runners \
  --filter='status.state=FAILED AND labels.gh-tier=gcp-small' --format='table(name.basename(),updateTime)'
gcloud batch jobs describe <job> --location europe-west10 --project acme-runners --format='yaml(status.statusEvents)'
```

The usual causes are `boot_baked_image = true` before the family `gh-runner` has an image, and a machine type that `batch_location`
does not offer. After the fix, deleting the failed Batch jobs lets the tier start again at the next run.

## The VM runs but the job does not start

Read the output of the VM's script with the `uid` from `describe`. Do it soon: the controller deletes the record of a job that has
ended, though the logs remain.

```bash
gcloud logging read 'logName="projects/acme-runners/logs/batch_task_logs" AND labels.job_uid="<uid>"' \
  --project acme-runners --freshness=1d --order=asc --format='value(textPayload)'
```

If the runner registered and still takes no job, check that the runner group admits the repository. When a runner fails to install,
nothing has to be re-run: the controller starts another.

## A job fails with `command not found`

The VM booted the stock Ubuntu image, which has no toolchain. Check that `boot_baked_image` is `true` and that the family has an
image:

```bash
gcloud compute images describe-from-family gh-runner --project acme-runners --format='value(name,creationTimestamp)'
```

[Runner image](../architecture/runner-image.md) lists what the baked image holds.

## A job's cache is not saved or restored

With `cache_enabled`, the jobs' caches go to the unit's cache service. A failure there is a warning in the job's log, and the job
goes on without the cache. The jobs' artifact calls pass through the service on their way to GitHub, so a service that is down
fails those too. Read what it says:

```bash
gcloud logging read 'resource.labels.service_name="cache" AND severity>=WARNING' \
  --project acme-runners --freshness=1h --limit=20 --format='table(timestamp,severity,httpRequest.status,jsonPayload.message)'
```

| You see | Meaning |
|---|---|
| No line at all from the service, not even at `INFO` | The runner uses GitHub's cache. Its VM started before the cache was turned on |
| `cache miss` on every run | The key or the paths differ between save and restore, or the save was on another branch: a job restores from its own branch and the default branch, as on GitHub |
| `409` on `CreateCacheEntry` | The entry exists already or another job is saving it. Normal when jobs share a key |
| `429` | More jobs save at once than the one instance takes ([Why these choices](../architecture/cache-service.md#why-these-choices)) |

To go back to GitHub's cache, set `cache_enabled = false` and apply. That deletes the bucket with its entries.
