# Maintaining a unit

Upgrading a unit, rotating its secrets, rolling back an image and removing it. The names are those of the example unit in
[Installing a unit](../guides/installing-a-unit.md).

## Upgrading

1. Read the [notes](https://github.com/voron-software/terraform-google-github-runner-controller/releases) of every release between
   yours and the new one. They say when a release needs a particular controller release, or a wider role for the deployer.
2. Change the module's `ref` and the image action's to the same new tag, and `controller_image` if the notes ask for it, in one
   change.
3. Read the plan. A replaced instance template is normal. A plan that destroys or replaces a secret is not: do not apply it.
4. Apply, then run the image workflow, so that the image comes from the same release.

A new controller release alone is a change of `controller_image` and an apply.

Do not fall more than a few weeks behind. The runner comes with the image action's release, and GitHub stops giving jobs to a runner
after roughly 30 days behind the newest version
([One source for the runner version](../architecture/runner-image.md#one-source-for-the-runner-version)). Rebuilding the image does
not help: it installs the version its release pins. A tool such as Renovate or Dependabot can propose the new tag in the image workflow.

## Rotating the secrets

The service pins each secret's newest version by its number, so a new version reaches the controller with the next apply and not
before. The plan then shows one update of the controller service and nothing else.

**The App's private key.**

1. Generate a second key in the App's settings. The old one keeps working.
2. Add it, delete the local file, and apply:

   ```bash
   gcloud secrets versions add github-app-private-key --project acme-runners --data-file=new.pem
   ```

3. Run a job. Then delete the old key in the App's settings and disable the old version:

   ```bash
   gcloud secrets versions disable <old version> --secret github-app-private-key --project acme-runners
   ```

**The webhook secret.** The controller accepts one secret at a time, so deliveries between steps 2 and 3 fail with `401`. Pick a
quiet moment.

1. Add a new value:

   ```bash
   WEBHOOK_SECRET="$(openssl rand -hex 32)"
   printf '%s' "$WEBHOOK_SECRET" | gcloud secrets versions add github-webhook-secret --project acme-runners --data-file=-
   ```

2. Apply.
3. Put the same value in the App's webhook settings, then `unset WEBHOOK_SECRET`.
4. Redeliver what failed in between from the App's "Recent Deliveries", and disable the old version.

Never disable the newest version of a secret. The next apply would pin it, and the controller could not start. To go back to an
older value, add it again as a new version.

## Rolling back an image

A failed image build changes nothing. An image that builds but breaks jobs is deleted, and the family falls back to the one before
it. The image action keeps three:

```bash
gcloud compute images list --project acme-runners --no-standard-images --filter='family=gh-runner' --sort-by='~creationTimestamp'
gcloud compute images delete <image> --project acme-runners
```

## Removing a unit

1. **Stop new jobs and image builds.** Delete the image workflow, or its schedule goes on creating build VMs and images. Move the
   other workflows to other runners and let the running jobs finish. In scale set mode, apply
   `controller_mode = "webhook"` next, and wait for the log line `retired the tier's runner scale set` for each tier: the scale
   sets are on GitHub's side, and no apply removes them.
2. **Uninstall the App** from the organisation, so that no more deliveries arrive.
3. **Delete what is left in Batch**, which is not in the state. Deleting a Batch job deletes its VM:

   ```bash
   gcloud batch jobs list --location europe-west10 --project acme-runners --filter='labels.gh-runner=true' --format='value(name.basename())'
   gcloud batch jobs delete <job> --location europe-west10 --project acme-runners
   ```

4. **Delete the unit.** If the project holds nothing else, delete the project, and then the root's state:

   ```bash
   gcloud projects delete acme-runners
   ```

   To keep the project, remove the `module "unit"` block and the outputs that read it from the root, keep the `google` provider's
   configuration, and apply. `tofu destroy` does not work here: the two secrets have `prevent_destroy`, which guards them for as long
   as the block is there. The apply deletes the secrets with every version, and the cache bucket with its contents if the cache was
   on. The images are not in the state either, so delete them as in [Rolling back an image](#rolling-back-an-image).
   Nor are the workload identity pool and the deployer account the image workflow used: delete them if nothing else uses them.
5. **On GitHub**, delete the App and the runner group.

Cloud Tasks refuses a deleted queue's name for seven days, so the same project cannot hold a unit with the same tiers again before
that. The same goes for a tier that is removed and added back.
