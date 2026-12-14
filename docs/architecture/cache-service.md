# Cache service

An optional part of a unit, in `cache.tf`: a Cloud Run service that stands in for GitHub's Actions cache for the unit's runners, and
the Cloud Storage bucket it keeps the entries in. The service is a second program of the controller's codebase, deployed from its
own image. How it works, its protocol, its objects and its configuration are in that codebase's `docs/architecture/cache-service.md`;
this page says what the module creates for it and why.

While the cache is on, the module gives the controller the service's URL as `RUNNER_CACHE_SERVICE_URL`, and the controller hands it
to each runner VM, whose runner points the job's actions at it. With the cache off the controller's environment does not have the
variable, and the runners use GitHub's cache. The URL is also the output `cache_url`.

## Turning it on

The cache is on exactly when `cache_image` is set, and off by default, so a unit that upgrades the module plans no change. A
separate switch would allow a cache that is on with no image to run.

| Variable | Default | Meaning |
|---|---|---|
| `cache_image` | null | The service's image, pinned by the rules of `controller_image`. Setting it creates everything below |
| `cache_ingress` | `internal` | `internal` or `all` ([Ingress](#ingress)) |
| `cache_max_instances` | 4 | Most instances at once, 1 to 100 |

The unit's organisation, `github_org_id`, is the one owner whose jobs may use the cache: the service gets it as
`CACHE_REPOSITORY_OWNER_IDS`, and refuses a runtime token whose `repository_owner_id` is another. The service's optional settings
keep its own defaults. Turning the cache on
needs more of the deployer than the rest of the unit ([Deployer requirements](../reference/deployer-requirements.md)): the Cloud
Storage and IAM Credentials APIs, `roles/storage.admin`, and the full `roles/iam.serviceAccountAdmin`.

## What it creates

All of it in `batch_location`, the runners' region, so that a save never leaves Google's network and a restore is a read in the same
region:

| Resource | Name | Settings |
|---|---|---|
| Bucket | `<project>-gh-cache` | Standard class, uniform access, public access prevention enforced, versioning off, soft delete off, and three lifecycle rules: `uploads/` and `pending/` deleted at age 1 day, `entries/` 7 days after their `customTime` |
| Service account | `cache-runtime` | `roles/storage.objectUser` on the bucket, `roles/iam.serviceAccountTokenCreator` on itself, no project role |
| Cloud Run service | `cache` | Runs as `cache-runtime`; 0 to `cache_max_instances` instances, CPU only during requests, 1 vCPU and 512Mi on the second generation, HTTP/2 to the container (`h2c` on 8080), a 3600 s request timeout, invoker check off, ingress from `cache_ingress` |

The service's environment is `CACHE_BUCKET`, `CACHE_BASE_URL` and `CACHE_REPOSITORY_OWNER_IDS`, the last being `github_org_id`, the
same value the controller gets as `GITHUB_ORG_ID`. `CACHE_BASE_URL` and the controller's `RUNNER_CACHE_SERVICE_URL` are the same
URL. HTTP/2 to the container is what lets the 64 MiB blocks of a save through Cloud Run, whose limit is 32 MiB without it; the
measurement is in the controller codebase's design doc.

## Why these choices

- **The bucket's name starts with the project id.** Bucket names are global and every other name of a unit is a fixed literal. The project
  id is globally unique and a project holds one unit, so the name is fixed and cannot collide with another unit's.
- **The bucket is destroyed with its contents** (`force_destroy`). The secrets are protected from destruction because they hold
  what a person added and no apply can bring back. The bucket holds a cache, which the next save rebuilds, and without this, turning
  the cache off would fail for as long as any entry is younger than its eviction, which is always while the cache is used.
- **Versioning and soft delete are off.** A deleted block, reservation or evicted entry stops billing at once, and nothing in the
  bucket is worth recovering.
- **`CACHE_BASE_URL` is the deterministic URL**, `https://cache-<project number>.<batch_location>.run.app`, made the way the
  controller's is (`sweep.tf`). The service's `uri` and `urls` are known only once it exists, and the URL is an input of that same
  service, so reading either would make the service depend on itself. Cloud Run serves this form beside the hashed one.
- **The account signs as itself and nothing else.** The service signs its download URLs with IAM Credentials `signBlob`, so no key
  file exists. An account does not hold that on itself by default, and a project-level grant would let it sign as every account in
  the project, the deploy identity included. The binding on the account is the module's one service account IAM binding.
- **The invoker check is off**, as on the controller ([Security model](security-model.md#the-cache-service-authenticates-every-caller)).
- **The APIs are not enabled by the module**, which enables none ([Deployer requirements](../reference/deployer-requirements.md)).

## Ingress

`internal` admits only traffic that arrives through a VPC network of the unit's project, a layer in front of the service's own token
check. Cloud Run documents that requests from a VPC network of the same project are internal even when the VM has an external
address, and that such VMs need no further setup
([Restrict network ingress](https://docs.cloud.google.com/run/docs/securing/ingress)). Private Google Access matters only for VMs
with no external address and no Cloud NAT
([Private networking](https://docs.cloud.google.com/run/docs/securing/private-networking)), and every runner VM has an external
address ([Instance templates](instance-templates.md)). That a runner VM actually reaches an `internal` service is not yet shown; if
it does not, `cache_ingress = "all"` is the fallback, and the service still refuses every request without a valid runtime token of
an allowed owner.

The runners' subnet, `default` in `batch_location`, belongs to the project and not to the module
([Deployer requirements](../reference/deployer-requirements.md#what-the-project-has)), so the module sets none of its options.
