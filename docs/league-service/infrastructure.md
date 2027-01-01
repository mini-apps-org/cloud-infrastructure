# league-service — build the infrastructure from zero

How to go from nothing to a running `https://be.mvip-league.com` deployed by CI. Do the steps in
order; each one ends with a check.

---

## 1. What gets built

Status as of 2027-01-01, after the rebuild's `make tf-apply` (`make tf-plan` → `No changes.`):
✅ exists · 🟡 partly done · ⬜ not created.

Made by: **Pre-flight** — by hand, before `make tf-apply` (Steps 1–3) · **Terraform** — `make tf-apply
STACK=league` (Step 4) · **Manual** — by hand, after the apply (Steps 5–12).

| Resource | Name | Made by | Status |
| --- | --- | --- | --- |
| Terraform state bucket | `gs://league-tfstate` | Pre-flight (Step 1) | 🟡 Exists, holds the league state. **Versioning still off**: run Step 1's `--versioning` line |
| Global static IP | `league-service-ip` | Terraform | ✅ Exists (`136.110.139.203`), kept through the rebuild, in Terraform state |
| Artifact Registry | `league-repository` | Terraform | ✅ Exists with its images, kept through the rebuild, in Terraform state |
| Cloud SQL instance + database | `league-app-instance` / `league-backend` | Terraform | ✅ Created new (`db-g1-small`, running). Database is **empty** |
| GKE cluster + spot node pool | `league-cluster` / `default-pool` | Terraform | ✅ Created new, running |
| App identity (Cloud SQL) | GSA `league-sql` ↔ KSA `league/league-service` | Terraform | ✅ GSA + IAM created new, in Terraform state |
| CI identity | WIF `league-github-pool/league-github`, GSAs `league-builder`, `league-deployer` | Terraform | ✅ Pool + provider kept; GSAs + IAM created new. All in Terraform state |
| Grafana identities | GSAs `grafana-gmp-syncer`, `grafana-logs-reader` | Terraform | ✅ GSAs + IAM created new, in Terraform state |
| Cloudflare DNS + SSL | A `be.mvip-league.com` → static IP; SSL Full (strict); Always HTTPS | Manual (Step 6) | ✅ Live, made in the dashboard. Still valid: the static IP was kept |
| `postgres` password | — | Manual (Step 5) | ⬜ Not set on the new instance |
| Origin certificate, OAuth client | Cloudflare Origin CA; Google OAuth web client | Manual (Step 6) | ✅ Exist; certificate backed up |
| Container image | `league-service:<tag>` | Manual (Step 7): push a tag, league-be CI builds it | ✅ `0.13.0` pinned in `helm/values/league.yaml`, digest matches the registry. league-be's `release.yaml` not yet switched to `league-builder` |
| Namespace, Secrets, deployer RBAC | `league`, `league-service-secrets`, `league-service-origin-tls`, Role `league-deployer` | Manual (Step 8) | ⬜ Not on the new cluster; Secrets backed up in `league-cluster-backup-20261218/` (its `DB_PASSWORD` is the old instance's) |
| Database schema | `league-be/db/migrations` | Manual (Step 9) | ⬜ Not run on the new database |
| App release | Helm `league-service` | Manual (Step 10), then CI on master (Step 11) | ⬜ Not deployed |
| Monitoring (optional) | Grafana, syncer, Alloy, cloudflared | Manual (Step 12) | ⬜ Not deployed; `cloudflared-token`, `alloy-loki` Secrets backed up; Grafana disk snapshot `grafana-league-20261218` kept |

Secret values (DB password, keys, tokens, certificates) are never put in Terraform or git.

---

## 2. Prerequisites

**Access**

- Owner on GCP project `vincent-mini-apps-project` (number `225614846438`), with billing enabled.
- Admin on the Cloudflare zone serving `be.mvip-league.com`, with the domain's nameservers on
  Cloudflare.
- Push rights on `mini-apps-org/league-be` and `mini-apps-org/cloud-infrastructure`.
  `terraform/league/ci.tf` trusts exactly these two repos.

**Tools:** `gcloud` with `gke-gcloud-auth-plugin`, `terraform` (≥ 1.17, < 2.0), `kubectl`, `helm`
(v4.3.1), `cloud-sql-proxy` (v2), `psql`, `yq`, `openssl`, `curl`.

**Must exist before `make tf-apply STACK=league`.** Terraform creates everything in Step 4,
but not the things it runs on. Each row below is either created by hand in Steps 1–3 or comes with
the project. Check every row before the first apply.

| # | What | Why Terraform needs it | Made by | Check |
| --- | --- | --- | --- | --- |
| 1 | GCP project `vincent-mini-apps-project`, billing linked | Every resource; GKE, Cloud SQL and the static IP refuse to create without billing | By hand | `gcloud billing projects describe $PROJECT_ID --format='value(billingEnabled)'` → `True` |
| 2 | APIs enabled: `container`, `sqladmin`, `compute`, `artifactregistry`, `iam`, `iamcredentials`, `sts`, `cloudresourcemanager`, `dataplex` | Each resource type calls its API; `dataplex` because `sql.tf` sets `enable_dataplex_integration` | Step 1 | `gcloud services list --enabled --format='value(config.name)'` lists all nine |
| 3 | State bucket `gs://league-tfstate`, versioned | `backend.tf`: `terraform init` fails without it. Never in Terraform, so a stack can't destroy its own state | Step 1 | `gcloud storage buckets describe gs://league-tfstate --format='value(versioning_enabled)'` → `True` |
| 4 | Your Application Default Credentials, as a project Owner | `providers.tf` authenticates with ADC, never a key file | Step 1 | `gcloud auth application-default print-access-token >/dev/null && echo ok` |
| 5 | `default` VPC with a subnet in `asia-southeast1` | `cluster.tf` names no network, so the cluster lands on `default` | Comes with the Compute API, unless an org policy or someone deleted it | `gcloud compute networks subnets list --network=default --filter='region:asia-southeast1'` shows one subnet |
| 6 | Default Compute Engine service account, enabled | The node pool runs as it (`cluster.tf` sets no `service_account`) | Comes with the Compute API | `gcloud iam service-accounts describe 225614846438-compute@developer.gserviceaccount.com --format='value(disabled)'` → empty |
| 7 | `terraform/league/terraform.tfvars` with `authorized_cidrs` | The variable has no default; plan stops and asks | Step 3 (git-ignored) | `grep -c authorized_cidrs terraform/league/terraform.tfvars` → `1` |
| 8 | Names free: `league-app-instance`, `league-github-pool` | Both stay reserved after deletion | Time, or a rename | See the table below |

Terraform creates everything else: the cluster and node pool, the Cloud SQL instance and
database, the static IP, the registry, every GSA and IAM binding, and the WIF pool. What it
deliberately doesn't create comes after the apply (Steps 5–9): the `postgres` password, the
Cloudflare DNS and SSL settings, the namespace, the Secrets and the deployer RBAC.

**Cloudflare is not in Terraform, by choice.** It's three settings that almost never change, and
the static IP they point at is kept for good (`prevent_destroy`). Managing them in Terraform would
put a Cloudflare token on every plan and put live DNS in the same apply as the cluster. Set them
by hand in Step 6. If you ever want them as code, give them a separate `terraform/cloudflare`
stack, so only that stack needs the token.

**Names that are reserved after deletion.** A same-week rebuild can fail on these:

| Name | Reserved for | Fix |
| --- | --- | --- |
| Cloud SQL `league-app-instance` | up to 7 days | Wait, or rename it in `sql.tf` and in `cloudSqlProxy.instance` in `helm/values/league.yaml` |
| WIF pool `league-github-pool` | 30 days | `gcloud iam workload-identity-pools undelete league-github-pool --location=global` and import it, or rename it in `ci.tf` and both workflows |

**Shell setup.** Run this in every shell used below:

```bash
cd <path>/cloud-infrastructure
export PROJECT_ID=vincent-mini-apps-project REGION=asia-southeast1 ZONE=asia-southeast1-a
export SECRETS=$PWD/secrets              # git-ignored (.gitignore: /secrets/)
mkdir -p $SECRETS && chmod 700 $SECRETS
```

✅ `git check-ignore -q secrets/x && echo ignored` → `ignored`. Check before the first secret lands there.

Copy every secret generated below into a password manager as soon as it exists.

---

## 3. Steps

### Step 1 — GCP: account, APIs, state bucket

```bash
gcloud config configurations activate personal
gcloud auth login && gcloud auth application-default login     # Terraform uses ADC
gcloud config set project $PROJECT_ID

gcloud services enable container.googleapis.com sqladmin.googleapis.com compute.googleapis.com \
  artifactregistry.googleapis.com iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  cloudresourcemanager.googleapis.com monitoring.googleapis.com logging.googleapis.com \
  dataplex.googleapis.com

gcloud storage buckets create gs://league-tfstate --location=$REGION --uniform-bucket-level-access
gcloud storage buckets update gs://league-tfstate --versioning
```

✅ `gcloud storage buckets describe gs://league-tfstate --format='value(versioning_enabled)'` → `True`

### Step 2 — Cloudflare: check the zone

Nothing to create. The static IP `league-service-ip` is kept across rebuilds (`prevent_destroy`,
already in Terraform state), so the `be` record made for it stays valid while the cluster is gone.
This step only checks that nothing else gets in its way:

1. The zone serving `be.mvip-league.com` shows **Active** on its Overview page, so the domain's
   nameservers point at Cloudflare.
2. **DNS → Records:** look only at records whose name is exactly `be` (shown as
   `be.mvip-league.com`). Leave every other record alone: the apex and `www` CNAMEs serve the
   Vercel frontend, and `monitoring` is Grafana's tunnel.
   - **One `A be` record whose content is the static IP** (below, `136.110.139.203` today): keep it.
     Deleting it only takes the site down until Step 6 adds it back.
   - **An `A be` record pointing anywhere else:** delete it. Two A records would split traffic
     between them.
   - **An `AAAA be` or `CNAME be` record:** delete it. An AAAA sends IPv6 visitors elsewhere, and a
     CNAME blocks the A record.

```bash
gcloud compute addresses describe league-service-ip --global --format='value(address)'
```

✅ `dig +short NS mvip-league.com` lists only `*.ns.cloudflare.com` servers, and the zone has
exactly one `be` record: `A` → the address above, Proxied.

### Step 3 — Repo: prepare Terraform for a fresh build

```bash
cat > terraform/league/terraform.tfvars <<EOF
authorized_cidrs = ["$(curl -4s https://ifconfig.me)/32"]
EOF
```

✅ `terraform -chdir=terraform/league fmt -check` passes.

### Step 4 — Terraform: create the cloud resources

Every row of [Must exist before `make tf-apply`](#2-prerequisites) must pass first.

```bash
make tf-init STACK=league
make tf-plan STACK=league       # expect: 25 to add, 0 to change, 0 to destroy
make tf-apply STACK=league      # ~10–15 min
terraform -chdir=terraform/league output
```

If the apply fails:

- **Spot capacity timeout:** run `make tf-apply STACK=league` again.
- **Cluster rejects `initial_node_count = 0`:** in `cluster.tf`, set `initial_node_count = 1` and
  `remove_default_node_pool = true`.

✅ `make tf-plan STACK=league` → `No changes.`

### Step 5 — Set the `postgres` password

The `Lg9-` prefix guarantees the upper, lower, digit and symbol the instance's password policy
requires.

```bash
DB_PASSWORD="Lg9-$(openssl rand -base64 24)"
gcloud sql users set-password postgres --instance league-app-instance --password "$DB_PASSWORD"
printf '%s' "$DB_PASSWORD" > $SECRETS/db-password && chmod 600 $SECRETS/db-password
```

✅ `gcloud sql instances describe league-app-instance --format='value(state)'` → `RUNNABLE`

### Step 6 — Cloudflare edge, origin certificate and OAuth client

1. **Cloudflare, in the `mvip-league.com` zone.** These are by hand, not in Terraform (§2):
   - **DNS → Records:** if Step 2 kept an `A be` record, check its content equals
     `terraform -chdir=terraform/league output -raw ingress_ip` and skip to the next bullet.
     Otherwise **Add record:** type `A`, name `be`, IPv4 = that output, **Proxied** (orange cloud),
     TTL Auto.
   - **SSL/TLS → Overview:** encryption mode **Full (strict)**. Anything lower sends unvalidated
     traffic to the origin.
   - **SSL/TLS → Edge Certificates:** **Always Use HTTPS** on. The Ingress refuses plain HTTP, so
     without this a visitor gets a 520 instead of a redirect.
2. **Cloudflare → SSL/TLS → Origin Server → Create Certificate:**
   - Hostnames `be.mvip-league.com` and `*.be.mvip-league.com`.
   - Save the certificate as `$SECRETS/mvip-league-be-origin.pem` and the key as
     `$SECRETS/mvip-league-be-origin.key`. The key is shown only once.
3. **GCP console → Google Auth Platform:**
   - Create the consent screen.
   - Create a **Web application** client with redirect URI
     `https://be.mvip-league.com/api/v1/auth/google/callback`.
   - Keep the client ID and secret. Use `placeholder` for both if you don't need login yet; the
     app only rejects empty values.

✅ `openssl x509 -in $SECRETS/mvip-league-be-origin.pem -noout -checkhost be.mvip-league.com` → `does match`

✅ `curl -sI http://be.mvip-league.com` → `301` to `https://`. The HTTPS side can only be checked
after Step 10.

### Step 7 — Build the first image

In `league-be/.github/workflows/release.yaml`, switch the identity from the old `github-pool` /
`github-actions` to the new one:

```yaml
WORKLOAD_IDENTITY_PROVIDER: projects/225614846438/locations/global/workloadIdentityPools/league-github-pool/providers/league-github
SERVICE_ACCOUNT: league-builder@vincent-mini-apps-project.iam.gserviceaccount.com
```

Merge that change to `league-be` master, then push a **new** tag. An old tag would rerun the old
workflow file.

```bash
git -C <path>/league-be tag 0.14.1 && git -C <path>/league-be push origin 0.14.1
```

When the release is green, pin the image in this repo:

```bash
REPO=asia-southeast1-docker.pkg.dev/$PROJECT_ID/league-repository/league-service TAG=0.14.1
DIGEST=$(gcloud artifacts docker images describe "$REPO:$TAG" --format='value(image_summary.digest)')
yq -i ".image.tag = \"$TAG\" | .image.digest = \"$DIGEST\"" helm/values/league.yaml
```

✅ `yq '.image' helm/values/league.yaml` shows the new tag and a `sha256:` digest.

### Step 8 — Kubernetes: namespace, Secrets, deployer RBAC

```bash
gcloud container clusters get-credentials league-cluster --zone $ZONE --dns-endpoint
kubectl get nodes                                    # one Ready node

kubectl create namespace league

ENCRYPTION_KEY=$(openssl rand -base64 32)
printf '%s' "$ENCRYPTION_KEY" > $SECRETS/encryption-key && chmod 600 $SECRETS/encryption-key

# oauth-client-id / oauth-client-secret: one value per file, from Step 6's OAuth client.
kubectl -n league create secret generic league-service-secrets \
  --from-literal=DB_PASSWORD="$(cat $SECRETS/db-password)" \
  --from-literal=GOOGLE_OAUTH_CLIENT_ID="$(cat $SECRETS/oauth-client-id)" \
  --from-literal=GOOGLE_OAUTH_CLIENT_SECRET="$(cat $SECRETS/oauth-client-secret)" \
  --from-literal=ENCRYPTION_KEY="$ENCRYPTION_KEY"

kubectl -n league create secret tls league-service-origin-tls \
  --cert=$SECRETS/mvip-league-be-origin.pem --key=$SECRETS/mvip-league-be-origin.key

kubectl apply -f k8s/deployer-rbac/league.yaml       # must exist before the first CI deploy
```

✅ `kubectl auth can-i create deployments -n league --as=league-deployer@vincent-mini-apps-project.iam.gserviceaccount.com` → `yes`

### Step 9 — Database schema

```bash
# Terminal 1
cloud-sql-proxy vincent-mini-apps-project:asia-southeast1:league-app-instance --port 5433

# Terminal 2
cat > $SECRETS/prod-migrate.env <<EOF
DB_HOST=127.0.0.1
DB_PORT=5434
DB_USER=postgres
DB_PASSWORD=$(cat $SECRETS/db-password)
DB_NAME=league-backend
DB_SSLMODE=disable
EOF
make -C <path>/league-be migrate FILE_ENV=$SECRETS/prod-migrate.env
rm $SECRETS/prod-migrate.env
```

> ⚠️ Never run `make seed` against production. It replaces all data with development data.

✅ The output ends in `migrate: done`. Stop the proxy.

### Step 10 — Deploy the app

```bash
make apply SVC=league
kubectl -n league get ingress league-service -w      # until ADDRESS = the ingress_ip output
make health SVC=league
```

The new load balancer takes 10–15 minutes before it stops returning 502. Don't re-apply during
that time.

✅ `make health SVC=league` → `"ok":true` with the Step 7 tag.

### Step 11 — Hand over to CI and back up

1. **Check the workflow values.** `terraform -chdir=terraform/league output -raw workload_identity_provider`
   and `deployer_sa` must equal the values in `.github/workflows/deploy-league.yaml`.
2. **Commit and merge.** Commit `terraform/league/`, `k8s/`, `.github/workflows/` and
   `helm/values/league.yaml` on a branch, then merge to master. That runs **Deploy league-service**.
3. **Check the park/resume targets:** `make league-down && make tf-plan STACK=league` → `No changes.`,
   then `make league-up`.
4. **Back up the Secrets.** Nothing else holds them:

```bash
BACKUP=~/league-cluster-backup-$(date +%Y%m%d); mkdir -p $BACKUP && chmod 700 $BACKUP
for s in league-service-secrets league-service-origin-tls; do
  kubectl -n league get secret $s -o json > $BACKUP/league.$s.json
done
```

✅ The **Deploy league-service** workflow is green on master.

### Step 12 — Monitoring (optional)

| Do | Runbook |
| --- | --- |
| Install Grafana: `helm upgrade --install grafana grafana/grafana --version 10.5.15 -n monitoring --create-namespace -f helm/monitoring/grafana-values.yaml` | [grafana.md §3–4](grafana.md#3-install-grafana) |
| GMP data source + datasource-syncer | [grafana.md §5](grafana.md#5-gmp-data-source-and-syncer) |
| Cloudflare Access + tunnel + `cloudflared` for `monitoring.mvip-league.com` | [grafana-public-access.md](grafana-public-access.md) |
| Grafana Cloud Loki + Alloy (`grafana/alloy` 1.15.0) | [grafana-loki.md](grafana-loki.md) |

✅ `curl -sI https://monitoring.mvip-league.com` → `302` to Cloudflare Access.

---

## 4. Done when

- [ ] `make health SVC=league` → `"ok":true`
- [ ] `make tf-plan STACK=league` → `No changes.`
- [ ] **Deploy league-service** is green on master
- [ ] A new `league-be` tag publishes an image to `league-repository`
- [ ] Secrets are backed up, and every generated value is in the password manager
