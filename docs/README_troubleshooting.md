# Troubleshooting

Failures in the order a deploy hits them. Find the phase you're in. `<svc>` is `auth`,
`recommendations` or `league`; the namespace is `<svc>`, and the Deployment, app container and
KSA are `<svc>-service`. Edge and HTTPS problems: [README_edge.md](README_edge.md#symptoms).

## 0. Read the failure first

- `rollout status … exceeded its progress deadline` is a timer, not a cause. Go to the pod:
  `make ps SVC=<svc>`, then `make events SVC=<svc>`.
- `describe pod` on a pod from an **old ReplicaSet** shows an old spec. Check which revision you're
  looking at:
  `kubectl -n <svc> get rs -o custom-columns='NAME:.metadata.name,REV:.metadata.annotations.deployment\.kubernetes\.io/revision,READY:.status.readyReplicas'`
- With `maxUnavailable: 1` (auth, recommendations), the Deployment's `Available: True` can be
  true with nothing running. Trust `Progressing`, not `Available`.
- Both containers at once: `kubectl -n <svc> logs -f deploy/<svc>-service --all-containers --prefix`
- Skip the load balancer: `kubectl -n <svc> port-forward deploy/<svc>-service 8080:<port>`, then
  `curl -s localhost:8080/api/v1/health`.

## 1. Access and identity

- **"Not found" for something you created** → you're on the other cluster.
  `kubectl config current-context`.
- **`Forbidden` naming an unexpected account** → the gcloud account is wrong, not the context.
  kubectl mints its token from the **active** gcloud configuration. `gcloud config get account`.
- **kubectl hangs** → your IP left `authorized_cidrs`. Use `get-credentials … --dns-endpoint`, or
  update `terraform.tfvars` (league).
- **The error looks like a missing IAM role** → check the active account before changing bindings.

## 2. Rendering and applying

- **`namespaces "<svc>" not found`** → create the namespace and its Secrets by hand first. Render
  offline with `helm template <svc>-service helm/mini-app-service -n <svc> -f helm/values/<svc>.yaml`.
- **`invalid ownership metadata`** → the objects were made by `kubectl apply`. Adopt them:
  [README_helm-adoption.md](README_helm-adoption.md).
- **Selector change rejected** → the selector is immutable. Delete and recreate the Deployment.

## 3. Pod `Pending`

- **`Insufficient cpu` / `memory`** → the sum of **requests** on the node exceeds allocatable. The
  node can be idle and still refuse.
  `kubectl describe node | sed -n '/Allocated resources/,/^Events/p'`
- **A crashlooping old pod** still holds its CPU request and can block the new one.
- **`NotTriggerScaleUp`** → the autoscaler has declined. Nothing will rescue the pod. Add capacity
  or lower requests.
- **`binding volumes: context deadline exceeded`, PVC `Pending` with `ZONE_RESOURCE_POOL_EXHAUSTED`**
  → GCP has no capacity for that disk type in the zone. Wait, or change the storage class:
  [README_monitoring.md](league-service/README_monitoring.md#grafana-stays-pending-the-disk-was-never-created).
- **Rollout stuck with `maxUnavailable: 0`** → two copies don't fit. Use `1/0`
  ([README_platform.md](README_platform.md#clusters)).

## 4. Container won't start

- **`CreateContainerConfigError`** → the Secret is missing, or in another namespace. There are no
  app logs. List its keys:
  `kubectl -n <svc> get secret <svc>-service-secrets -o go-template='{{range $k,$v := .data}}{{$k}}{{"\n"}}{{end}}'`
  → `DB_PASSWORD`, `ENCRYPTION_KEY`, `GOOGLE_OAUTH_CLIENT_ID`, `GOOGLE_OAUTH_CLIENT_SECRET`.
  After creating it: `make restart SVC=<svc>`.
- **`ImagePullBackOff`, `manifest unknown`** → the tag or digest in the values file doesn't exist:
  `gcloud artifacts docker images list …/<svc>-repository --include-tags`.
- **`ImagePullBackOff`, `denied`** → check the repository path and region before touching IAM.
- **`exec format error`** → an arm64 image on amd64 nodes. Build with `--platform linux/amd64`
  (league-be's CI already does). `docker buildx imagetools inspect <image> | grep -i platform`.
- **Old code after a redeploy** → a moved tag with `IfNotPresent`. Pin the digest; never move a
  deployed tag.

## 5. App exits on config

- **`config: <NAME> is required`** → that value is empty. All four Secret keys and the embedded
  redirect URL are required on every service, even where no route uses them.
- **`secret: key must decode to 32 bytes`** → `ENCRYPTION_KEY` must be `openssl rand -base64 32`,
  not `-hex 32`.
- **Missing Secret vs empty value**: missing → `CreateContainerConfigError` (phase 4); empty →
  CrashLoopBackOff naming the key.
- **Connects somewhere unexpected** → `DATABASE_URL` is set. It overrides every `DB_*` value.

## 6. Workload Identity and Cloud SQL access

- **`IAM returned 403 … iam.serviceAccounts.getAccessToken`** → the KSA → GSA
  `workloadIdentityUser` binding is missing.
- **`failed to get instance: … PermissionDenied`** → the GSA lacks `roles/cloudsql.client`.
- **Cloud SQL names `…-compute@developer.gserviceaccount.com`** → the pod fell back to the node's
  identity. Check the KSA annotation and the member `…svc.id.goog[<svc>/<svc>-service]`; a typo is
  silent.
- **Cluster-level**: `gcloud container clusters describe <cluster> --zone asia-southeast1-a --format='value(workloadIdentityConfig.workloadPool)'`
  must print `vincent-mini-apps-project.svc.id.goog`.
- **`Cloud SQL Admin API has not been used`** → enable `sqladmin.googleapis.com`.
- **The identity the pod really has:**
  ```bash
  kubectl -n <svc> run wi-test --rm -it --restart=Never --image=google/cloud-sdk:slim \
    --overrides='{"spec":{"serviceAccountName":"<svc>-service"}}' -- gcloud auth list
  ```
- `started successfully` in the proxy log doesn't prove access: it dials Cloud SQL only on the
  first connection. New IAM bindings take a minute or two.

## 7. The proxy sidecar

- **Restarts every 60 s, exit code 143, clean logs** → the startup probe is failing and the kubelet
  sends SIGTERM. The probe needs `--health-check`, `--http-address=0.0.0.0`, `--http-port=9090`
  and `httpGet /startup :9090` together ([README_chart.md](README_chart.md#the-cloud-sql-proxy-sidecar)).
- **One or two `connection refused` at start** → normal; the probe fires before the port binds.
- **The app dies before the proxy is ready** → the proxy must be a native sidecar
  (`initContainers` + `restartPolicy: Always`).

## 8. Database

- **`context deadline exceeded` on ping** → the proxy can't reach Cloud SQL. Read `make logs-proxy SVC=<svc>`.
- **`connection refused` on 127.0.0.1:5432** → the proxy isn't listening, or `DB_PORT` ≠ `--port`.
- **`password authentication failed`** → `DB_PASSWORD` doesn't match the instance. IAM opens the
  connection; the database user still needs the password. Reset it with
  `gcloud sql users set-password postgres --instance=<instance> --prompt-for-password`, update the
  Secret, restart. On the shared instance this changes the password for both auth and
  recommendations.
- **`database "…" does not exist`** → `gcloud sql databases list --instance=<instance>`.
- **Green health, failing requests** → the schema is missing. Health never touches the database.

## 9. Reaching the service

- **curl hangs or 502** → check endpoints:
  `kubectl -n <svc> get endpointslice -l kubernetes.io/service-name=<svc>-service -o jsonpath='{.items[*].endpoints[*].addresses}'`
- **Empty** → the pod isn't Ready, or the selector or `targetPort` name doesn't match.
- **Endpoint present, still 502** → the app binds a port other than `containerPort`.

## 10. OAuth and CORS

- **`redirect_uri_mismatch`** → the URI must match the Google console's Authorized redirect URIs
  byte for byte (scheme, trailing slash, path).
- **CORS error in the browser, curl works** → the browser's origin isn't the allowed one. For auth
  and recommendations that's `FRONTEND_URL`; league's comes from its embedded `production.yaml`
  ([README_platform.md](README_platform.md#environment)).
- **Callback fails with no `oauth_tx` cookie** (auth) → known bug in auth-be:
  [README_auth-service.md](recommendation-service/README_auth-service.md#open-issues).

## 11. A change that does nothing

- **`config:` edit** → apply it with `make apply`; editing the live ConfigMap doesn't roll pods.
- **Secret edit** → `make restart SVC=<svc>`.
- **The pod disappeared and came back** → spot preemption. Expected with one spot node.
  `kubectl get events -A --field-selector reason=Preempted`.
