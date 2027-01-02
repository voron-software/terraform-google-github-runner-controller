# Costs

What a unit adds to the Google Cloud bill, so that you can estimate it before you install one and explain it afterwards. The unit
runs in your project, so Google bills you for it directly.

Prices are Google's list prices in US dollars for `europe-west10` (the VMs) and `europe-west3` (the rest), as billed in December
2026. Other regions differ, and [Spot prices](https://cloud.google.com/spot-vms/pricing) move over time.

## What a job costs

A runner VM exists for one job and is deleted after it, so its cost is its lifetime: the job plus the boot and the removal, a few
minutes together. Batch itself is free.

| Part | Price | `e2-medium`, 20 GB | `e2-standard-2`, 20 GB | `e2-standard-4`, 40 GB | `e2-standard-8`, 80 GB |
|---|---|---|---|---|---|
| vCPUs, Spot | $0.0051 to $0.0056 per vCPU-hour | $0.005 | $0.010 | $0.020 | $0.041 |
| Memory, Spot | $0.0007 per GiB-hour | $0.003 | $0.005 | $0.011 | $0.022 |
| Boot disk, `pd-balanced` | $0.154 per GiB-month | $0.004 | $0.004 | $0.008 | $0.017 |
| External IPv4 address | $0.0025 per hour | $0.003 | $0.003 | $0.003 | $0.003 |
| **One VM for an hour** | | **$0.015** | **$0.022** | **$0.042** | **$0.082** |

`e2-medium` is billed as one vCPU, though it shows two.

A runner that waits for a job costs the same as one that runs it. The controller starts runners for waiting jobs only, and removes
those that stay idle.

## Traffic

Traffic out of the VMs to the internet is often the largest single line, and the one that surprises. The runners use the Standard
network tier, where [the first 200 GiB a month are free](https://cloud.google.com/vpc/pricing) and the rest costs $0.085 per GiB.
Traffic in is free.

What leaves the VM: image pushes to a registry outside Google Cloud, artifact uploads, saves to GitHub's cache, and the job's log,
which is sent to GitHub while the job runs. To send less:

- Turn the cache on ([Cache service](../architecture/cache-service.md)). Saves then stay in Google's network.
- Push images to Artifact Registry in `batch_location`.
- Upload only the artifacts something reads.

## With no job running

| Part | Cost a month |
|---|---|
| The controller on Cloud Run | About $0.40 for the run every five minutes, before Cloud Run's free tier. Nothing between requests |
| Cloud Scheduler, one job | $0.10. An account's first three jobs are free |
| Secret Manager, two secrets | $0.06 for each version that is not destroyed. An account's first six are free |
| Images, the newest three | About $0.40 at $0.05 per GiB-month |
| Image build, weekly | About $0.05 for an on-demand `e2-standard-2` for some minutes |
| Cloud Tasks, Cloud Logging | Normally within the free tiers |

Google's [free tier](https://docs.cloud.google.com/free/docs/free-cloud-features) is counted per billing account, so other
projects may have used it up.

Google may also list Network Intelligence Center for the VMs. In December 2026 it billed those lines and credited them in full.

## With the cache on

| Part | Price |
|---|---|
| Stored entries | $0.025 per GiB-month. An entry goes after `cache_retention_days` without use |
| Cloud Storage writes and listings | $0.005 per 1,000. Each save takes several, a large one more |
| Cloud Storage reads | $0.0004 per 1,000 |
| The cache service on Cloud Run | $0.000034 per vCPU-second while it serves a request. Uploads pass through it, and downloads come from the bucket |

## Keeping it bounded

- `max_runners` bounds the VMs. The most a tier can cost is its `max_runners` times its hourly price times the hours in the month:
  two `e2-standard-2` runners that never stop come to about $33 a month.
- `runner_max_run_seconds` bounds each VM, 6 hours by default. A job that hangs costs at most that.
- Nothing in the unit bounds traffic. Set a [budget](https://docs.cloud.google.com/billing/docs/how-to/budgets) on the project, which
  tells you when spending passes an amount and stops nothing.

To see what each tier cost, turn on the
[billing export to BigQuery](https://docs.cloud.google.com/billing/docs/how-to/export-data-bigquery): every runner VM has the label
`gh-tier`.
