# cloud-infrastructure

Helm chart, per-service values, Terraform and runbooks for the `my-mini-apps` backends on GKE, in
project `vincent-mini-apps-project`.

| Service | Cluster | Public host | Docs |
| --- | --- | --- | --- |
| `league-service` | `league-cluster` (Terraform) | `https://be.mvip-league.com` | [build from zero](docs/league-service/README_infrastructure.md) · [monitoring](docs/league-service/README_monitoring.md) · [Cloud Logging](docs/league-service/README_cloud-logging.md) |
| `auth-service` | `vincent-cluster` | `https://auth.vincentn.dev` | [rebuild + open issues](docs/recommendation-service/README_auth-service.md) |
| `recommendations-service` | `vincent-cluster` | `https://recommendations-be.vincentn.dev` | [rebuild](docs/recommendation-service/README_recommendations-service.md) |

## Status

The only status table; other docs link here. Checked **2027-01-01**.

| | State |
| --- | --- |
| **league-service** | ✅ Live, image `0.15.0`, `/api/v1/health` OK. Terraform plan: no changes |
| league state bucket `gs://league-tfstate` | 🟡 Versioning **off**: `gcloud storage buckets update gs://league-tfstate --versioning` |
| league-be release identity | 🟡 `release.yaml` still uses the old `github-pool` / `github-actions`, not `league-builder` |
| league monitoring | ⬜ Not installed ([README_monitoring.md](docs/league-service/README_monitoring.md)) |
| **auth-service, recommendations-service** | ⏸️ Parked: `vincent-cluster` and `recommendations-app-instance` are deleted. Kept: static IPs `auth-service-ip` and `recommendations-service-ip` (billed while unused), both registries, GSAs `auth-sql` and `recommendations-sql` |
| `terraform/shared` | 🟡 Its backend still names the deleted bucket `vincent-mini-apps-tfstate`, so `make tf-init STACK=shared` fails |

## Docs

| Doc | For |
| --- | --- |
| [README_platform.md](docs/README_platform.md) | **Every value**: project, clusters, Cloud SQL, names, ports, resources, env. Start here |
| [README_chart.md](docs/README_chart.md) | Why the chart's fields are set the way they are |
| [README_edge.md](docs/README_edge.md) | Cloudflare, load balancer and TLS; adding a host; edge errors |
| [README_troubleshooting.md](docs/README_troubleshooting.md) | Failures by symptom, in deploy order |
| [README_terraform.md](docs/README_terraform.md) | Terraform concepts as used here: stacks, state, imports, lifecycle, drift |
| [README_helm-adoption.md](docs/README_helm-adoption.md) | Handing `kubectl`-created objects to Helm |
| [README_cluster-creation.md](docs/README_cluster-creation.md) | A GKE cluster with `gcloud`, flag by flag (generic) |
| [README_deployment-workflow.md](docs/README_deployment-workflow.md) | CI/CD design: services build images, this repo deploys |

## Layout

```
helm/mini-app-service/   the one chart every service uses
helm/values/<svc>.yaml   what differs per service
helm/monitoring/         Grafana, Alloy, cloudflared on league-cluster
terraform/league/        league's cloud resources and CI identity
terraform/shared/        empty skeleton
k8s/deployer-rbac/       namespace RBAC for the CI deployers
docs/                    README_*.md runbooks and references
secrets/                 local secret files, git-ignored
```

## How things are managed

| | |
| --- | --- |
| Cloud resources | league: Terraform (`make tf-plan` / `tf-apply STACK=league`), applied locally; CI only runs `fmt` and `validate`. auth, recommendations: `gcloud` |
| Kubernetes objects | Helm (`make apply SVC=<svc>`), or CI when `helm/values/<svc>.yaml` changes on `master` |
| Namespaces and Secrets | By hand with `kubectl`, never in the chart, Terraform or git |
| Cloudflare | By hand in the dashboard |
| Images | Built by each service repo's CI on a git tag; pinned here by tag **and** digest |

## Quick reference

```bash
gcloud config get account                     # vinhnguyentan99@gmail.com
gcloud container clusters get-credentials league-cluster --zone asia-southeast1-a --dns-endpoint

make diff   SVC=league                        # preview
make apply  SVC=league                        # deploy, waits for the rollout
make health SVC=league                        # {"ok":true,...}
make rollback SVC=league                      # previous Helm revision
make league-down / make league-up             # park / resume league to save cost
```

`make` refuses to run when the kubectl context doesn't match the cluster for `SVC`.

## Known tradeoffs

- **One spot node, one replica per service.** A preemption is a full outage.
- **Images are pinned by digest by hand.** That makes `make rollback` meaningful, and a new image
  a two-step change (tag, then digest).
- **Cloudflare isn't in Terraform.** Three settings that rarely change; keeping them out avoids a
  Cloudflare token on every plan.
