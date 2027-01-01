# Platform values

Every value that decides where and how the three services run. This is the only place these
values are listed; other docs link here. For league, `terraform/league/*.tf` is the source of truth
for cloud resources, and this page follows it.

Live status is in the [README](../README.md#status), not here.

## Project

| | |
| --- | --- |
| Project | `vincent-mini-apps-project` (number `225614846438`) |
| gcloud configuration | `personal` |
| Region / zone | `asia-southeast1` / `asia-southeast1-a` |
| Workload Identity pool | `vincent-mini-apps-project.svc.id.goog` (one per project, shared by every cluster) |
| Registry | `asia-southeast1-docker.pkg.dev/vincent-mini-apps-project/<svc>-repository/<svc>-service` |

## Clusters

| | `vincent-cluster` (auth, recommendations) | `league-cluster` (league) |
| --- | --- | --- |
| Managed by | `gcloud` ([README_cluster-creation.md](README_cluster-creation.md)) | Terraform, `terraform/league/cluster.tf` |
| Node pool | `minimal-pool`: 1 × `e2-medium`, spot | `default-pool`: 1 × `e2-medium`, spot |
| Allocatable CPU | 940m | 940m |
| CPU requested | 926m with both services (98%) | 706m for GKE system pods alone (2027-01-01); league adds 75m, 150m during a rollout |
| Rollout strategy | `maxUnavailable: 1` / `maxSurge: 0` (the chart default) | `maxUnavailable: 0` / `maxSurge: 1` |
| kubectl context | `gke_vincent-mini-apps-project_asia-southeast1-a_vincent-cluster` | `gke_vincent-mini-apps-project_asia-southeast1-a_league-cluster` |

**Why the strategies differ.** On `vincent-cluster` two copies of a pod don't fit, so `0/1`
deadlocks: the old pod can't leave until the new one is Ready, and the new one can't schedule
until the old one leaves. `1/0` stops the old pod first, at the cost of a short outage per
rollout. `league-cluster` has room for the surge pod, so it rolls with no gap. Don't make them the
same.

`make` checks the current kubectl context against the cluster for `SVC` and stops on a mismatch.
Raw `kubectl` doesn't.

## Cloud SQL

| | auth | recommendations | league |
| --- | --- | --- | --- |
| Instance | `recommendations-app-instance` (shared) | `recommendations-app-instance` (shared) | `league-app-instance` (Terraform) |
| Tier | `db-perf-optimized-N-8` (Enterprise Plus) | same instance | `db-g1-small` (Enterprise), zonal, backups off |
| Database (`DB_NAME`) | `recommendations-backend` | `recommendations-backend` | `league-backend` |
| User | `postgres` | `postgres` | `postgres` |

The proxy sidecar reaches each instance over its public IP with IAM (`roles/cloudsql.client` on
the service's GSA). There's no VPC peering and no authorized network.

## Per-service names

| | auth | recommendations | league |
| --- | --- | --- | --- |
| Source repo (from this repo) | `../auth-be` | `../recommendations/recommendations-be` | `../league/league-be` |
| Values file | `helm/values/auth.yaml` | `helm/values/recommendations.yaml` | `helm/values/league.yaml` |
| Namespace | `auth` | `recommendations` | `league` |
| Release = Deployment = Service = KSA | `auth-service` | `recommendations-service` | `league-service` |
| GSA (Cloud SQL) | `auth-sql@…` | `recommendations-sql@…` | `league-sql@…` (Terraform) |
| Secrets (by hand) | `auth-service-secrets`, `auth-service-origin-tls` | `recommendations-service-secrets`, `recommendations-service-origin-tls` | `league-service-secrets`, `league-service-origin-tls` |
| Container port | 9999 | 9998 | 9200 (metrics on 9091) |
| Public host | `auth.vincentn.dev` | `recommendations-be.vincentn.dev` | `be.mvip-league.com` |
| Cloudflare zone, record | `vincentn.dev`, `A auth` | `vincentn.dev`, `A recommendations-be` | `mvip-league.com`, `A be` |
| Origin certificate | `*.vincentn.dev` (shared, copied per namespace) | same | `be.mvip-league.com` + `*.be.mvip-league.com` |
| Global static IP | `auth-service-ip` (`34.8.170.48`) | `recommendations-service-ip` (`8.232.192.135`) | `league-service-ip` (`136.110.139.203`, Terraform) |

One GSA per service, never shared, so a grant to one service can't reach another. The Workload
Identity member is `vincent-mini-apps-project.svc.id.goog[<namespace>/<release>]`, which is why the
release name must always be `<svc>-service`.

## Resources

| | auth app | auth proxy | recommendations app | recommendations proxy | league app | league proxy |
| --- | --- | --- | --- | --- | --- | --- |
| CPU request / limit | 100m / 500m | 50m / 200m | 50m / 500m | 25m / 200m | 50m / 500m | 25m / 200m |
| Memory request / limit | 128Mi / 256Mi | 64Mi / 128Mi | 128Mi / 256Mi | 64Mi / 128Mi | 128Mi / 256Mi | 64Mi / 128Mi |

## Environment

The ConfigMap is `config:` in the values file plus the chart defaults (`APP_ENV=production`,
`DB_HOST=127.0.0.1`, `DB_PORT=5432`, `DB_USER=postgres`, `DB_SSLMODE=disable`). `PORT` is rendered
from `containerPort`.

| Key | auth | recommendations | league |
| --- | --- | --- | --- |
| `DB_NAME` | `recommendations-backend` | `recommendations-backend` | `league-backend` |
| `BASE_URL` | `https://auth.vincentn.dev` | `https://recommendations-be.vincentn.dev` | `https://be.mvip-league.com` |
| `FRONTEND_URL` | `http://localhost:5173` ⚠️ read, still a placeholder | `http://localhost:5173` ⚠️ read, still a placeholder | set, **not read** |
| `GOOGLE_OAUTH_REDIRECT_URL` | set, **not read** | — | set, **not read** |
| `SESSION_TTL` / `SESSION_IDLE_TTL` | `12h` / `30m` | — | `12h` / `30m` |
| `ENCRYPTION_KEY_VERSION` | — | — | `1` |
| `GOOGLE_ALLOWED_HD` | — | — | `""`, **not read** |
| `DATABASE_URL` | — | must stay unset | must stay unset |

- **"Not read"** means the app takes the value from its embedded `production.yaml` and has no
  environment override. Changing it needs a code change and a new image. league's embedded values
  are already the production ones: CORS origin and frontend `https://www.mvip-league.com`, redirect
  `https://be.mvip-league.com/api/v1/auth/google/callback`.
- **`FRONTEND_URL`** (auth, recommendations) is both the post-login redirect and the only allowed
  CORS origin. While it's localhost, every browser request from the real frontend fails.
- **`DATABASE_URL`**, if set at all, wins over every `DB_*` value and bypasses the proxy.

Every service's Secret needs all four keys: `DB_PASSWORD`, `GOOGLE_OAUTH_CLIENT_ID`,
`GOOGLE_OAUTH_CLIENT_SECRET`, `ENCRYPTION_KEY`. `config.Load()` rejects an empty one even where no
route uses it (recommendations uses only `DB_PASSWORD`). `ENCRYPTION_KEY` must be
`openssl rand -base64 32`: it must decode to exactly 32 bytes, and changing it logs every user
out.

## Commands

```bash
make apply SVC=<svc>      # helm upgrade --install, waits for the rollout
make diff  SVC=<svc>      # preview against the live cluster
make rollback SVC=<svc>   # previous Helm revision, ConfigMap included
make ps | logs | logs-proxy | events | status | restart | history | health  SVC=<svc>
make league-down / league-up            # park league: node pool 0 + Cloud SQL stopped
make tf-init | tf-plan | tf-apply STACK=league|shared
```

`SVC` is `auth`, `recommendations` (default) or `league`.

Before any `kubectl` work, check both halves of your identity. kubectl's token comes from the
**active gcloud configuration**, so the right context alone isn't enough:

```bash
gcloud config get account           # vinhnguyentan99@gmail.com
kubectl config current-context      # the cluster for SVC
gcloud container clusters get-credentials <cluster> --zone asia-southeast1-a --dns-endpoint
```
