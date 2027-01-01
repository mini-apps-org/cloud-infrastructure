# auth-service

**Parked.** `vincent-cluster` and `recommendations-app-instance` have been deleted, so auth-service
isn't running. What's kept: static IP `auth-service-ip`, `auth-repository` with its images, and
GSA `auth-sql` with its IAM bindings. Values: [README_platform.md](../README_platform.md). Chart
fields: [README_chart.md](../README_chart.md).

This page rebuilds it. Steps 1–2 create what auth **and** recommendations share; do them once.

## 1. Cluster (shared)

```bash
gcloud container clusters create vincent-cluster --zone asia-southeast1-a \
  --release-channel regular --workload-pool=vincent-mini-apps-project.svc.id.goog \
  --num-nodes 1 --machine-type e2-medium --spot
gcloud container clusters get-credentials vincent-cluster --zone asia-southeast1-a
kubectl get nodes                                   # one Ready node
```

The node pool is created with `GKE_METADATA` when `--workload-pool` is set. What each flag does:
[README_cluster-creation.md](../README_cluster-creation.md). The initial pool is named
`default-pool`; older docs and commands say `minimal-pool`.

✅ `gcloud container clusters describe vincent-cluster --zone asia-southeast1-a --format='value(workloadIdentityConfig.workloadPool)'`
→ `vincent-mini-apps-project.svc.id.goog`

## 2. Cloud SQL (shared)

Pick a tier on purpose. The old instance was `db-perf-optimized-N-8` (Enterprise Plus), far more
than two small services need; league runs on `db-g1-small`.

```bash
gcloud sql instances create recommendations-app-instance --region asia-southeast1 \
  --database-version POSTGRES_18 --edition ENTERPRISE --tier db-g1-small
gcloud sql databases create recommendations-backend --instance recommendations-app-instance
gcloud sql databases create auth_service            --instance recommendations-app-instance
gcloud sql users set-password postgres --instance recommendations-app-instance --prompt-for-password
```

Keep the password in the password manager: both services' Secrets need it.

## 3. Identity

`auth-sql` still holds `roles/cloudsql.client` and the `workloadIdentityUser` binding for
`…svc.id.goog[auth/auth-service]`. The member string doesn't name a cluster, so it works on the
new one. Check it:

```bash
gcloud iam service-accounts get-iam-policy auth-sql@vincent-mini-apps-project.iam.gserviceaccount.com \
  --format=json | grep -A2 workloadIdentityUser
```

## 4. Schema

auth-be's migration targets a database named `auth_service`, but `helm/values/auth.yaml` says
`DB_NAME: "recommendations-backend"`. Use the separate database (created in step 2): set
`DB_NAME: "auth_service"` in `helm/values/auth.yaml`, then apply the migration through the proxy.
auth-be has no migrate target; `db/migrations/00001_init.sql` is plain SQL:

```bash
cloud-sql-proxy vincent-mini-apps-project:asia-southeast1:recommendations-app-instance --port 5433 &
psql "host=127.0.0.1 port=5433 dbname=auth_service user=postgres sslmode=disable" \
  -f ../auth-be/db/migrations/00001_init.sql
kill %1
```

✅ `\dt` in the same `psql` connection lists `users` and `sessions`.

## 5. Namespace and Secrets

```bash
kubectl create namespace auth
kubectl -n auth create secret generic auth-service-secrets \
  --from-literal=DB_PASSWORD='<password>' \
  --from-literal=GOOGLE_OAUTH_CLIENT_ID='<client id>' \
  --from-literal=GOOGLE_OAUTH_CLIENT_SECRET='<client secret>' \
  --from-literal=ENCRYPTION_KEY="$(openssl rand -base64 32)"
kubectl -n auth create secret tls auth-service-origin-tls --cert=<vincentn.dev origin cert> --key=<key>
```

The `*.vincentn.dev` Origin certificate lives only in Cloudflare (SSL/TLS → Origin Server) and
the old cluster. If the key is lost, create a new one there. Save `ENCRYPTION_KEY` as soon as it
exists: changing it logs everyone out.

## 6. Deploy

```bash
make diff  SVC=auth
make apply SVC=auth
make health SVC=auth                 # {"ok":true,"env":"production"}
```

The Cloudflare `A auth` record still points at `auth-service-ip`, which was kept. The first
deploy takes 10–15 minutes before the load balancer stops returning 502
([README_edge.md](../README_edge.md)).

**Verify past the health check**, which never touches the database:

```bash
kubectl -n auth logs deploy/auth-service -c auth-service | grep -E 'database connected|listening'
kubectl -n auth exec deploy/auth-service -c cloud-sql-proxy -- curl -s -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email
# want auth-sql@…, not …-compute@developer.gserviceaccount.com
```

Then call one endpoint that reads `users` or `sessions`.

## Shipping a new image

Push a tag in auth-be; `.github/workflows/release.yml` builds and pushes the image
(`make image-push TAG=<tag>` does the same from a laptop, with `--platform linux/amd64`). Then
pin it here:

```bash
REPO=asia-southeast1-docker.pkg.dev/vincent-mini-apps-project/auth-repository/auth-service
gcloud artifacts docker images describe $REPO:<tag> --format='value(image_summary.digest)'
```

Set `image.tag` and `image.digest` in `helm/values/auth.yaml` and merge (CI deploys), or
`make apply SVC=auth`.

## Open issues

- **Google login is broken by a cookie bug in auth-be.** `oauth_tx` is set with
  `Path=/api/v1/auth/google` and the `__Host-` prefix, which requires `Path=/`. Browsers drop it
  silently, so the callback fails with no `oauth_tx` cookie. Fix in auth-be: set `Path: "/"` for
  that cookie (keeps the `__Host-` protection), plus `TestOAuthTxCookiePathCoversRoutes`.
- **`FRONTEND_URL` is `http://localhost:5173`.** It's the post-login redirect and the only CORS
  origin. Set the real frontend origin before login can work.
- **`GOOGLE_OAUTH_REDIRECT_URL` in the values file is ignored.** The app reads it from its
  embedded `production.yaml`, which already has `https://auth.vincentn.dev/api/v1/auth/google/callback`.
- **Least privilege.** The app logs in as `postgres`, shared with recommendations. A dedicated
  `auth_app` user would stop a password change from affecting both.
