# recommendations-service

**Parked.** `vincent-cluster` and `recommendations-app-instance` have been deleted, so this service
isn't running. What's kept: static IP `recommendations-service-ip`, `recommendations-repository`
with its images, and GSA `recommendations-sql` with its IAM bindings. Values:
[README_platform.md](../README_platform.md). Chart fields: [README_chart.md](../README_chart.md).

It serves `GET /api/v1/health` and `GET /api/v1/places` from one table, `gm_places`.

## Rebuild

1. **Cluster and Cloud SQL:** steps 1–2 of [README_auth-service.md](README_auth-service.md), if
   not done yet. They're shared.
2. **Identity:** `recommendations-sql` keeps `roles/cloudsql.client` and the
   `workloadIdentityUser` binding for `…svc.id.goog[recommendations/recommendations-service]`:
   ```bash
   gcloud iam service-accounts get-iam-policy recommendations-sql@vincent-mini-apps-project.iam.gserviceaccount.com \
     --format=json | grep -A2 workloadIdentityUser
   ```
3. **Schema:** `gm_places` must exist in `recommendations-backend`. recommendations-be ships no
   migrations (there is no `db/` directory). The table comes from the scraper
   (`../recommendations/recommendations-scrapper`) or hand-written SQL, and the old data went with
   the deleted instance.
4. **Namespace and Secrets:**
   ```bash
   kubectl create namespace recommendations
   kubectl -n recommendations create secret generic recommendations-service-secrets \
     --from-literal=DB_PASSWORD='<postgres password>' \
     --from-literal=GOOGLE_OAUTH_CLIENT_ID=placeholder \
     --from-literal=GOOGLE_OAUTH_CLIENT_SECRET=placeholder \
     --from-literal=ENCRYPTION_KEY="$(openssl rand -base64 32)"
   kubectl -n recommendations create secret tls recommendations-service-origin-tls \
     --cert=<vincentn.dev origin cert> --key=<key>
   ```
   Only `DB_PASSWORD` is used. The other three are required by `config.Load()` even though no
   route uses them, so placeholders are fine.
5. **Deploy and verify:**
   ```bash
   make apply SVC=recommendations
   make health SVC=recommendations                                  # {"env":"production",…}
   curl -s https://recommendations-be.vincentn.dev/api/v1/places?limit=1   # rows, not 500
   ```
   `/places` is the real test: `/health` is green even with no table. The Cloudflare
   `A recommendations-be` record still points at the kept static IP.

## Shipping a new image

```bash
cd ../recommendations/recommendations-be && make image-push TAG=<tag>   # builds linux/amd64
gcloud artifacts docker images describe \
  asia-southeast1-docker.pkg.dev/vincent-mini-apps-project/recommendations-repository/recommendations-service:<tag> \
  --format='value(image_summary.digest)'
```

Set `image.tag` and `image.digest` in `helm/values/recommendations.yaml`, then merge (CI deploys)
or `make apply SVC=recommendations`. `--platform linux/amd64` matters: an arm64 image from a Mac
fails on the nodes with `exec format error`.

## Decision record: CPU on vincent-cluster

With both services, the single `e2-medium` had 926m of 940m CPU requested (98%); GKE's own pods
take ~701m. recommendations only fit after its requests were cut to 50m app + 25m proxy, and
rollouts need `maxUnavailable: 1` / `maxSurge: 0`. The options were a second node, a bigger node
(`e2-standard-2`, ~1930m allocatable), or smaller requests. Smaller requests were chosen to ship
first; a bigger node is the real fix, and lets both services use `0/1` and their original requests.
**On a rebuild, start with `e2-standard-2`** if both services will run. The full comparison is in
git history (`docs/recommendations-service/cpu-capacity-options.md`).

## Open issues

- **`FRONTEND_URL` is `http://localhost:5173`.** It's the only allowed CORS origin, so browsers on
  the real frontend are blocked.
- **Least privilege.** The app logs in as `postgres`, shared with auth. A dedicated
  `recommendations_app` user would stop a password change from affecting both.
