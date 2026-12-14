# Security model

What a job, the controller and a person can reach, and what limits each. The roles of the deployer are in
[Deployer requirements](../reference/deployer-requirements.md).

## A job is trusted code

Anyone who can push a workflow to a repository in the runner group runs commands on a VM with outbound internet access,
passwordless `sudo` and the root-equivalent `docker` group. Through `sudo` a job can also read the runner's own environment, which
holds the JIT config. That config is good for one runner only, and the VM is deleted after the job, so nothing the job does
outlives it. Restrict who can write to those repositories accordingly.

## Private repositories only

The runner group lists specific private repositories and refuses public ones. A pull request from a fork of a public repository
could otherwise run its own code on these machines.

## The runner account is nearly empty

A job can ask the metadata server for the VM's service account token. The `runner` account holds `roles/batch.agentReporter` and
`roles/logging.logWriter`, which Batch requires of every task account, so the token can write log entries and report task state
and open nothing else: no VM, no secret, no data. Any further role would go to every workflow in the runner group, so a test in
`tests/` fails if the account gains one.

## No inbound access, in two layers

A firewall rule per unit (`firewall.tf`) denies all ingress to the runner VMs and the image-build VM at priority 100, above the default
network's allow rules, and the image masks the SSH server, socket included. There is no route to log in to a runner; debug
through the job's logs in Cloud Logging.

## The controller authenticates every caller

Cloud Run's invoker check is off, because GitHub cannot present Google credentials. The controller verifies each webhook's
`X-Hub-Signature-256` and ignores deliveries from any installation but its own. `/sweep` accepts only a Google-signed ID token for
the controller's URL issued to the `controller-sweep` account, which Cloud Scheduler sends.

## The cache service authenticates every caller

The optional [cache service](cache-service.md) also has Cloud Run's invoker check off: its callers are the cache client and the
Azure SDK inside a job, which send GitHub's runtime token and cannot add a Google one. The service accepts a cache or forwarded
request only with a runtime token signed by GitHub whose `repository_owner_id` is the unit's organisation, `github_org_id`, and an upload only
with the secret its reservation handed out. Its ingress is `internal` by default, so only traffic through the project's VPC network
reaches it at all. Its account, `cache-runtime`, holds `roles/storage.objectUser` on the cache bucket and `signBlob` on itself and
nothing else; the `runner` account, whose token a job can read, gets no access to the bucket.

## The controller can act as any service account

The controller's `roles/iam.serviceAccountUser` is project-wide and unconditional. IAM conditions cannot target service accounts,
and a conditional binding would break every job submit. The cost is that the controller can act as any service account in the
project, the deployer's own account and `cache-runtime` included, so a compromised controller could submit a Batch job that runs as the deploy identity. A
compromised controller already holds `roles/batch.jobsEditor` and so can run code on VMs, which limits what the wider grant adds.

The grant stops at the project, and a project holds one unit, so no unit's controller can act as another unit's accounts
([Deployment units](deployment-units.md#why-one-unit-per-project)).

Target state: the unit binds `actAs` on its own `runner` account alone. A deployer that cannot write service account IAM policies,
as [Deployer requirements](../reference/deployer-requirements.md) allows, leaves the module unable to do it.

## Secrets are write-only for people

The App private key and the webhook secret live in Secret Manager. A secret operator can add and retire versions but not read
them, and the module reads only the number of the newest version, never a value, so its deployer need not read them either. Only
`controller-runtime` holds `secretAccessor`, on those two secrets.

## A unit reads one thing from another project

A unit builds its own runner image, so the only thing it reads across projects is the controller image, when it is not in the
unit's project: its Cloud Run service agent and its deployer need `roles/artifactregistry.reader` on that one repository
([Deployer requirements](../reference/deployer-requirements.md#what-the-registry-owner-grants)). It can pull the controller and cannot
push, tag or delete it. A job there runs with the unit project's accounts, so it reaches nothing of the registry owner's.

## The image is trusted code

Whatever is in the runner image runs in every job. It is rebuilt weekly from third-party installers on a build VM with no
credentials and no inbound access, only from `main` (a protected environment), and it holds no secret and no runner registration.
A change to `image/` deserves the review `runner.sh` gets. The exposure is in
[Runner image](runner-image.md#limits-and-risks).

## Every VM is deleted

Deletion has two links and one backstop. Batch deletes the VM when the script exits. The reconcile, at least every five minutes,
deletes the Batch job of a runner that finished, removes idle runners GitHub has no job for, and deletes a job running past its
grace with no runner registered. The 6-hour maximum run duration ends a task that is still running. A VM whose runner never comes
online while its tier's count still asks for a runner can run for up to those 6 hours.
