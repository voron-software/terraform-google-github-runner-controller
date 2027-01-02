# Installing a unit

How to install a deployment unit for a GitHub organisation: a project, an OpenTofu root that calls the module, a GitHub App, a
runner group, the two secret versions and an image build. Each step that changes the root is applied with `tofu apply`, by hand or
by whatever pipeline applies the root. The organisation below is `acme-org`; replace it.

OpenTofu adds no secret version, and a controller cannot start without both, so the unit is created with its controller off, a
person adds the versions, and a second apply turns it on.

## Before you start

- **Quota.** Each runner VM is a Spot VM with an external IPv4 address, because a NAT gateway for the runners was rejected on cost
  ([Why not Cloud NAT](../architecture/instance-templates.md#why-not-cloud-nat)). The project's Compute Engine quotas therefore cap
  how many jobs run at once, whatever each tier's `max_runners` says: `IN_USE_ADDRESSES` in `batch_location` (one per running VM,
  the image build VM included) and `CPUS_ALL_REGIONS` (the vCPUs of every running VM), besides the regional vCPU quota. A new
  project's quotas may be low: with 4 addresses and 12 vCPUs, at most 4 two-vCPU jobs run at once, and fewer while an image build
  runs. A job that cannot get quota waits in Batch instead of failing, so too little quota shows up as queueing and not as errors.
  Look at the limits, and ask for an increase of addresses and vCPUs together before the first real load
  ([Quota](../reference/tiers.md#quota) has how the tiers share them):

  ```bash
  gcloud compute regions describe europe-west10 --project acme-runners --flatten=quotas \
    --format='table(quotas.metric,quotas.limit,quotas.usage)'
  gcloud compute project-info describe --project acme-runners --flatten=quotas \
    --format='table(quotas.metric,quotas.limit,quotas.usage)'
  ```

- **Cost.** Google bills the unit to your project: VM time, traffic above 200 GiB a month, and about a dollar a month when no job
  runs ([Costs](../reference/costs.md)).

- **The controller image.** The module deploys a controller image that it does not build, pinned by `controller_image`. Cloud Run
  must be able to pull it when the controller is turned on (step 7). A public image on `ghcr.io` needs nothing more: the module
  pulls it through a remote repository in the unit's project
  ([Deployment units](../architecture/deployment-units.md#where-the-images-come-from)).

- **The controller's mode.** `controller_mode` says how the controller learns that jobs wait. It is a setting of the service alone,
  so an apply switches it at any time.

  | `controller_mode` | Where the count comes from | A job can wait when | `runs-on` |
  |---|---|---|---|
  | `"webhook"`, the default | The controller's own list, built from the App's `workflow_job` deliveries | Its `queued` delivery was lost. It waits until the delivery is redelivered or another runner of the tier is idle | The tier label, with or without `self-hosted` |
  | `"scale-set"` | GitHub, which assigns queued jobs to a runner scale set per tier | GitHub does not assign it, which happens to some jobs while the tier has no runner. The controller notices and starts one, half an hour later or more | The tier label alone |

## Steps

1. **Project.** Create a project for the unit, with the APIs, the network and a deployer that holds the roles in
   [Deployer requirements](../reference/deployer-requirements.md). If the controller image is in another project's registry, whoever
   owns that registry grants the unit's Cloud Run service agent and deployer read access to it
   ([What the registry owner grants](../reference/deployer-requirements.md#what-the-registry-owner-grants)).
2. **Create the unit, controller off.** Call the module from the unit's root, with the GitHub ids at `0` until they exist:

   ```hcl
   module "unit" {
     source = "git::https://github.com/voron-software/terraform-google-github-runner-controller.git?ref=v<X.Y.Z>"

     controller_enabled = false

     project_id                 = "acme-runners"
     location                   = "europe-west3"
     batch_location             = "europe-west10"
     github_org_id              = 1234567
     github_app_id              = 0
     github_app_installation_id = 0
     github_runner_group_id     = 0
     controller_image           = "europe-west3-docker.pkg.dev/<registry-project>/cloudrun/controller:v<X.Y.Z>"
     runner_tiers = {
       gcp-small = { machine_type = "e2-medium", boot_disk_gb = 20, max_runners = 2 }
     }
   }

   output "webhook_url" {
     value = module.unit.webhook_url
   }
   ```

   `github_org_id` is the organisation's numeric id, which exists before the App: `gh api orgs/acme-org --jq .id`.

   A runner whose Batch job waits longer than `runner_pending_warn_seconds` (300 by default) for its VM is logged once as a
   `runner_waiting_for_vm` warning, which is usually a quota shortfall.

   Apply. It creates the unit's accounts, secrets (with no versions), firewall rule and instance templates, and prints the webhook
   URL, which is known before the controller exists.
3. **Image build.** A scheduled workflow in one of the organisation's private repositories builds the image the runners boot, with
   the image action of the same release as the module. It authenticates as the deployer, without a stored key, through workload
   identity federation. The project's owner sets that up once, with `<repository id>` from `gh api repos/acme-org/<repository> --jq .id`:

   ```bash
   gcloud services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com --project acme-runners
   gcloud iam workload-identity-pools create github --project acme-runners --location global
   gcloud iam workload-identity-pools providers create-oidc github --project acme-runners --location global \
     --workload-identity-pool github --issuer-uri "https://token.actions.githubusercontent.com" \
     --attribute-mapping "google.subject=assertion.sub,attribute.repository_id=assertion.repository_id" \
     --attribute-condition "assertion.repository_id == '<repository id>' && assertion.ref == 'refs/heads/main'"
   gcloud iam service-accounts add-iam-policy-binding deployer@acme-runners.iam.gserviceaccount.com --project acme-runners \
     --role roles/iam.workloadIdentityUser \
     --member "principalSet://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/github/attribute.repository_id/<repository id>"
   ```

   Here `deployer` is the deployer's service account and `123456789012` the project's number. The condition admits only workflows on
   `main` of that one repository: the deployer can change the whole project, so whoever can push to that branch can too. The ids are
   numeric because a name can be taken over after a rename or a deletion
   ([Workload Identity Federation with deployment pipelines](https://docs.cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines)).

   Then add the workflow, `.github/workflows/image.yml`:

   ```yaml
   name: Runner image
   on:
     schedule:
       - cron: "23 3 * * 1"
     workflow_dispatch:
   permissions: {}
   # A cancelled build would leave its VM behind.
   concurrency:
     group: runner-image
     cancel-in-progress: false
   jobs:
     build:
       # GitHub-hosted: it cannot wait for the runners whose image it builds.
       runs-on: ubuntu-latest
       timeout-minutes: 70
       permissions:
         contents: read
         id-token: write
       steps:
         - uses: google-github-actions/auth@v3
           with:
             workload_identity_provider: projects/123456789012/locations/global/workloadIdentityPools/github/providers/github
             service_account: deployer@acme-runners.iam.gserviceaccount.com
         - uses: google-github-actions/setup-gcloud@v3
         - uses: voron-software/terraform-google-github-runner-controller/image@v<X.Y.Z>
           with:
             project-id: acme-runners
             zone: europe-west10-b
   ```

   The deployer needs the roles in [Deployer requirements](../reference/deployer-requirements.md) that create and delete instances,
   disks and images. The zone is in `batch_location`. Run it once now (`gh workflow run image.yml`); it builds the family `gh-runner`
   ([Runner image](../architecture/runner-image.md)).
4. **GitHub App.** In `acme-org`'s settings, create a GitHub App:
   - Webhook: active, with the URL from step 2 and a secret generated now and kept for step 6
     (`WEBHOOK_SECRET="$(openssl rand -hex 32)"`). Nothing answers yet, so GitHub's deliveries fail until step 7.
   - Organization permission "Self-hosted runners": read and write. The controller registers and removes the
     runners with it, and in scale set mode manages the tiers' scale sets.
   - Repository permission "Actions": read-only. GitHub requires it to offer the `workflow_job` event, and the
     controller looks up queued jobs with it.
   - Subscribe to the `workflow_job` event.
   - Where it can be installed: only this account.

   Generate a private key (a `.pem` download), install the App on the organisation with access to the same private repositories as
   the runner group below, and note the App ID and the installation id (the last segment of the installation's settings URL).
5. **Runner group.** Create an organisation runner group restricted to the chosen private repositories, with public repositories
   not allowed, and note its id:

   ```bash
   gh api orgs/acme-org/actions/runner-groups
   ```

6. **Secrets.** Someone who can add secret versions without reading them (`roles/secretmanager.secretVersionAdder`) adds the first
   version of both secrets:

   ```bash
   gcloud secrets versions add github-app-private-key --project acme-runners --data-file=app.pem
   printf '%s' "$WEBHOOK_SECRET" | gcloud secrets versions add github-webhook-secret --project acme-runners --data-file=-
   unset WEBHOOK_SECRET
   ```

   Delete the local `.pem` afterwards. The module manages no version, so no later apply replaces or recreates one.
7. **Turn the controller on.** Put the three ids in the module call, remove `controller_enabled = false` and apply. The apply
   creates the controller service, pinned to the newest version of each secret, and its sweep.
8. **Boot the baked image.** Once the family has an image:

   ```bash
   gcloud compute images describe-from-family gh-runner --project acme-runners --format='value(name,status)'
   ```

   set `boot_baked_image = true` and apply. Until then the VMs boot the stock Ubuntu image, on which the controller's VM script
   installs Docker and the runner at every boot. A family with no image gives every job a VM that cannot be created, which is why
   this waits.
9. **Check.** In a private repository of the runner group, run a job with `runs-on: gcp-small`. The job gets a VM within a minute
   or two, and the VM is deleted when the job ends. If not, see
   [Troubleshooting](../operations/troubleshooting.md).
10. **Turn the cache on (optional).** Without it, the jobs' `actions/cache`, build caches and sccache use GitHub's cache: every
    save leaves Google's network, which Google bills as egress, and every restore crosses the internet. With it, a second service of
    the unit keeps the entries in a bucket beside the runners ([Cache service](../architecture/cache-service.md)). No workflow
    changes.

    It needs controller release v0.4.0 or later in `controller_image`, two more APIs and, for the deployer, the roles that
    [Deployer requirements](../reference/deployer-requirements.md) mark "with the cache on":

    ```bash
    gcloud services enable storage.googleapis.com iamcredentials.googleapis.com --project acme-runners
    ```

    Set `cache_enabled = true` in the module call and apply. VMs that start from then on use it. The cache starts empty, since
    nothing is copied from GitHub's, so a job's first run saves and only later ones restore. Run a job that uses a cache twice,
    and look for `committed entry` and then `cache hit`:

    ```bash
    gcloud logging read 'resource.labels.service_name="cache" AND jsonPayload.message=("committed entry" OR "cache hit" OR "cache miss")' \
      --project acme-runners --freshness=1h --limit=20 --format='table(timestamp,jsonPayload.message,jsonPayload.key)'
    ```

    An unused entry is deleted after `cache_retention_days`, 7 by default. No size limit per repository applies, so a workflow
    that saves under a new key on every run grows the bucket until its old entries age out.

Alerts for a unit that has stopped working are in [Monitoring a unit](../operations/monitoring.md). Upgrading the unit, rotating its secrets and removing it are in [Maintaining a unit](../operations/maintaining-a-unit.md).
