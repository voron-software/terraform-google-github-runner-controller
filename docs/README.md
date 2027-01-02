# Documentation

| Folder | Doc | What it covers |
|---|---|---|
| `architecture/` | [Deployment units](architecture/deployment-units.md) | What a unit is, what it needs, its names, why one unit per project |
| | [Instance templates](architecture/instance-templates.md) | The per-tier VM template Batch creates runners from |
| | [Runner image](architecture/runner-image.md) | The image each unit builds, how, and who may do what |
| | [Security model](architecture/security-model.md) | The accounts, the firewall, the secrets and what a job can reach |
| | [Cache service](architecture/cache-service.md) | The optional cache service: its bucket, account and Cloud Run service, and their ingress |
| `reference/` | [Deployer requirements](reference/deployer-requirements.md) | APIs, roles and grants a project and its deployer need |
| | [Tiers](reference/tiers.md) | Tier rules, disk sizes and quotas |
| | [Costs](reference/costs.md) | What a job, an idle unit, its traffic and its cache cost, and what bounds them |
| `guides/` | [Installing a unit](guides/installing-a-unit.md) | A new unit for an organisation, from project to first job |
| `operations/` | [Troubleshooting](operations/troubleshooting.md) | A job that gets no runner, and what the logs, Batch and GitHub say about it |
| | [Monitoring a unit](operations/monitoring.md) | The log lines that say a unit has a problem, and alerts on them |
| | [Maintaining a unit](operations/maintaining-a-unit.md) | Upgrading, rotating the secrets, rolling back an image, removing a unit |
| | [Releases](operations/releases.md) | Cutting a release of the module and the image action, and choosing its version |
