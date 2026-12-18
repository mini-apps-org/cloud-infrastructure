# league-service — delete and rebuild `league-cluster`

How to delete `league-cluster` and bring it back with the same data, hostnames and dashboards.
Run everything from the repo root, in order.

**First, consider whether you need to delete it.** `make league-down` already stops the node and
Cloud SQL. GKE's free credit covers roughly one zonal cluster per billing account, so if this is
your only cluster, deleting it may save only the load balancer (~$18/month). Check Billing → Reports.

| Kept when the cluster is deleted | Lost unless backed up (§1) |
| --- | --- |
| Cloud SQL data, images, static IP, Google service accounts and their IAM bindings, Cloudflare setup | Every Kubernetes Secret, Grafana's database (dashboards, users, data sources) |

```bash
export CLOUDSDK_CORE_PROJECT=vincent-mini-apps-project
ZONE=asia-southeast1-a
BACKUP=~/league-cluster-backup-20261218     # wherever you keep the backup
SNAPSHOT=grafana-league-20261218
```

---

## 1. Check the backup

`$BACKUP` must hold these files. They are base64, **not encrypted**: never commit them, and keep a
copy in a password manager.

| File | Used in |
| --- | --- |
| `league.league-service-secrets.json` | §4 |
| `league.league-service-origin-tls.json` | §4 |
| `monitoring.cloudflared-token.json` | §6 |
| `monitoring.alloy-loki.json` | §6 |
| `monitoring.grafana.json` | Reference only. **Don't apply it**, see §6 |

```bash
ls -l "$BACKUP"
gcloud compute snapshots describe "$SNAPSHOT" --format='value(status)'   # READY
```

If the cluster has run since the backup, take a new one: Secrets or dashboards may have changed.

---

## 2. Delete the cluster

Delete the Ingress first. A controller inside the cluster removes the load balancer, so deleting
the cluster first can leave it behind, still billing.

```bash
gcloud container clusters get-credentials league-cluster --zone $ZONE --dns-endpoint
kubectl config current-context                     # must end in league-cluster
kubectl -n league delete ingress league-service
gcloud compute forwarding-rules list               # repeat until league's rule is gone

gcloud container clusters delete league-cluster --zone $ZONE
gcloud sql instances patch league-app-instance --activation-policy NEVER
```

Then look for leftovers. Grafana's old disk (`pvc-…`) usually remains; delete it only once the
snapshot is `READY`.

```bash
gcloud compute disks list
gcloud compute forwarding-rules list
```

Keep `league-service-ip`. It bills while idle (~$7/month), but releasing it means a new address and
a Cloudflare DNS change.

---

## 3. Create the cluster

Start Cloud SQL first, because the app can't start without it.

```bash
gcloud sql instances patch league-app-instance --activation-policy ALWAYS

gcloud container clusters create league-cluster \
  --zone $ZONE \
  --num-nodes 1 \
  --machine-type e2-medium \
  --spot \
  --disk-type pd-standard \
  --disk-size 30 \
  --workload-pool vincent-mini-apps-project.svc.id.goog \
  --release-channel regular \
  --enable-dns-access \
  --enable-master-authorized-networks \
  --master-authorized-networks "$(curl -4s https://ifconfig.me)/32"

gcloud container clusters get-credentials league-cluster --zone $ZONE --dns-endpoint
kubectl config current-context                     # must end in league-cluster
kubectl get nodes                                  # one Ready node
```

- **Keep the name, zone and workload pool.** The Makefile and CI use the name and zone, and Workload
  Identity uses the pool.
- **`--enable-dns-access`** lets GitHub Actions reach the cluster. `--dns-endpoint` does the same for
  your laptop, so a changed home IP doesn't lock you out.
- If spot capacity is unavailable, try again later.

---

## 4. Restore league's Secrets

```bash
kubectl create namespace league
kubectl apply -f "$BACKUP/league.league-service-secrets.json"
kubectl apply -f "$BACKUP/league.league-service-origin-tls.json"
kubectl -n league get secrets
```

Without the backup, recreate them with [prerequisites.md §4 and §5](prerequisites.md).

---

## 5. Deploy league

```bash
make apply SVC=league
kubectl -n league get ingress league-service -w    # wait for the static IP, then Ctrl-C
make health SVC=league
```

A new load balancer can take 5-10 minutes to pass health checks; a 502 until then is normal.
Cloudflare DNS needs no change, because the static IP is the same.

From here CI works again: merging to master deploys as usual.

---

## 6. Restore monitoring

Skip this section if you don't need Grafana yet.

**Secrets.** Don't apply `monitoring.grafana.json`. Helm creates that Secret itself, and refuses to
install if one it doesn't own already exists.

```bash
kubectl create namespace monitoring
kubectl apply -f "$BACKUP/monitoring.cloudflared-token.json"
kubectl apply -f "$BACKUP/monitoring.alloy-loki.json"
```

**Grafana's disk, before installing Grafana.** This creates a disk from the snapshot and reserves it
for the `grafana` claim that the Helm chart creates.

```bash
gcloud compute disks create grafana-league-restored \
  --source-snapshot "$SNAPSHOT" --type pd-balanced --zone $ZONE

kubectl apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolume
metadata:
  name: grafana-league-restored
spec:
  capacity:
    storage: 1Gi
  accessModes: ["ReadWriteOnce"]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: standard-rwo
  claimRef:
    namespace: monitoring
    name: grafana
  csi:
    driver: pd.csi.storage.gke.io
    fsType: ext4
    volumeHandle: projects/vincent-mini-apps-project/zones/asia-southeast1-a/disks/grafana-league-restored
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - key: topology.gke.io/zone
              operator: In
              values: ["asia-southeast1-a"]
YAML
```

**Grafana.**

```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update grafana
helm upgrade --install grafana grafana/grafana --version 10.5.15 \
  -n monitoring -f helm/monitoring/grafana-values.yaml
kubectl -n monitoring get pvc grafana              # Bound to grafana-league-restored
kubectl -n monitoring rollout status deploy/grafana
```

If the claim is bound to a `pvc-…` volume instead, Grafana started empty: check the PersistentVolume.

Log in with the password you used **before** the rebuild. It lives in the restored database; the new
`grafana` Secret holds an unrelated one.

**Metrics syncer.** Its Grafana token was only in the old cluster, so make a new one: in Grafana,
**Administration → Users and access → Service accounts → `datasource-syncer` → Add service account
token**. Use `kubectl -n monitoring port-forward svc/grafana 3000:80` to reach Grafana. Then:

```bash
kubectl -n monitoring annotate serviceaccount default \
  iam.gke.io/gcp-service-account=grafana-gmp-syncer@vincent-mini-apps-project.iam.gserviceaccount.com
```

Deploy it with [grafana.md §5, step 3](grafana.md#5-gmp-data-source-and-syncer). The restored data
source keeps its UID, `bg4rnj2fickcgc`.

**Tunnel and log shipping.**

```bash
kubectl -n monitoring apply -f helm/monitoring/cloudflared.yaml
helm upgrade --install alloy grafana/alloy --version 1.15.0 \
  -n monitoring -f helm/monitoring/alloy-values.yaml
kubectl -n monitoring rollout status deploy/cloudflared
kubectl -n monitoring rollout status deploy/alloy
```

---

## 7. Final check

| Check | Expect |
| --- | --- |
| `make health SVC=league` | `"ok":true` |
| `kubectl get pods -A \| grep -vE 'Running\|Completed'` | Only the header |
| `curl -sI https://monitoring.mvip-league.com` | `302` to Cloudflare Access |
| Grafana dashboards | Your old ones are there |
| Grafana → Explore → GMP → `up{namespace="league"}` | `1` |
| Actions → **Deploy league-service** → Run workflow on `master` | Green, so CI can reach the new cluster |

Keep the backup folder and the snapshot until all of these pass.
