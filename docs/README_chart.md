# The Helm chart

`helm/mini-app-service` is the one chart all three services deploy from. Each service's
`helm/values/<svc>.yaml` holds only what differs (values: [README_platform.md](README_platform.md)).
This page explains the fields that aren't obvious. Each one prevents a failure that has already
happened.

## What it renders

| Template | Object |
| --- | --- |
| `serviceaccount.yaml` | KSA `<svc>-service`, annotated with the GSA (`gcpServiceAccount`) |
| `configmap.yaml` | `<svc>-service-config` from `config:`, plus `PORT` from `containerPort` |
| `deployment.yaml` | app container + `cloud-sql-proxy` native sidecar |
| `service.yaml` | `ClusterIP` :80 → port `http`, NEG-annotated |
| `ingress.yaml` | `gce` Ingress: host, global static IP, TLS from `<svc>-service-origin-tls` |
| `podmonitoring.yaml` | GMP scrape, only when `podMonitoring.enabled` |

**Not in the chart, on purpose:**
- **The namespace.** A Helm-owned namespace is deleted by `helm uninstall`, with everything in it.
  It also has to exist before the Secrets, which have to exist before the pod.
- **Both Secrets.** Created with `kubectl create secret`, so no credential enters git or Helm's
  release history.

## Fields that must agree

YAML can't check these. Each break looks healthy on its own.

| Must agree | If it breaks |
| --- | --- |
| `PORT` (from `containerPort`) and the port the app binds | Probes hit a dead port. The pod never goes Ready. `containerPort` is informational; the app binds whatever `PORT` says |
| `DB_PORT` (5432) and the proxy's `--port=5432` | The app dials a closed port and exits: CrashLoopBackOff |
| `DB_NAME` and a database that has the schema | Starts fine, fails on the first real query. The health route never touches the database |
| Service `targetPort: http` and the container port **name** | The Service has no endpoints. curl hangs or gets 502 |
| Service selector and pod labels (`app: <svc>-service`) | Same as above |
| KSA name, `serviceAccountName`, and the `workloadIdentityUser` member `…[<ns>/<svc>-service]` | The proxy falls back to the node's identity. Cloud SQL rejects it |

## The cloud-sql-proxy sidecar

| Field | Why |
| --- | --- |
| In `initContainers` with `restartPolicy: Always` | A **native sidecar** (Kubernetes 1.29+) is fully started before the app. The app pings the database at boot and exits on failure, so an ordinary sidecar, which starts in parallel, loses the race |
| `--port=5432`, on 127.0.0.1 only | The database tunnel never leaves the pod |
| `--health-check --http-address=0.0.0.0 --http-port=9090` | The health server the probe needs. Kubelet probes from outside the pod's network, so it must listen on the pod IP. Only the health server does; the tunnel stays on loopback |
| `startupProbe: httpGet /startup :9090` | **Not** `tcpSocket` on 5432: kubelet can never reach a loopback port, so that probe always fails and kills the proxy every 60 s (exit code 143 = SIGTERM) |
| No `--credentials-file` | Workload Identity supplies the token. A key file would be a long-lived credential |

## The app container

| Field | Why |
| --- | --- |
| Image by tag **and** digest | The digest decides; the tag documents. `IfNotPresent` is only safe with an immutable reference, and `make rollback` is only meaningful with one |
| Port named `http` | The Service and all three probes refer to the name, so changing the port is one edit |
| `runAsNonRoot`, no `runAsUser` | The distroless `:nonroot` image already sets numeric UID 65532. Kubernetes can only verify `runAsNonRoot` against a numeric UID |
| `readOnlyRootFilesystem: true` | Safe: the apps log to stdout |
| Probes on `/api/v1/health`: startup 3 s × 20, readiness 10 s / 3 s × 3, liveness 20 s / 3 s × 3 | The handler doesn't touch the database, so a slow query can't evict a healthy pod. The flip side: a green probe proves nothing about the schema |

## Service and Ingress

| Field | Why |
| --- | --- |
| Service `ClusterIP` + `cloud.google.com/neg: {"ingress": true}` | Container-native load balancing: the load balancer sends to pod IPs and its health check copies the `readinessProbe`. A `LoadBalancer` Service would bill a second, unused address |
| `kubernetes.io/ingress.class: gce` | The only way to select GKE's controller. `spec.ingressClassName` is ignored on GKE, so "fixing" the deprecation warning leaves the Ingress with no controller and no address |
| `ingress.global-static-ip-name` | Must be a **global** address. One address backs one forwarding rule, so it can't be shared between services |
| `ingress.allow-http: "false"` | Cloudflare Full (strict) only uses 443. Needs **Always Use HTTPS** on the zone |

## Behaviour

- **A `config:` change rolls the pods by itself.** The pod template has a `checksum/config`
  annotation of the ConfigMap's data. This works through `make apply` or CI only. Editing the live
  ConfigMap with `kubectl` changes nothing.
- **A Secret change doesn't.** Secrets aren't in the chart. Replace the Secret, then
  `make restart SVC=<svc>`.
- **Labels.** The selector is exactly `app: <svc>-service` and is immutable. Helm's standard labels
  go on metadata only, never into the selector.
- **`config:` values must be quoted strings.** An unquoted number could render as `1e+06`, so the
  render fails instead.

Check a render before sending it:

```bash
helm lint helm/mini-app-service -f helm/values/<svc>.yaml
helm template <svc>-service helm/mini-app-service -n <svc> -f helm/values/<svc>.yaml \
  | grep -E 'containerPort|targetPort|PORT:|maxUnavailable|DATABASE_URL'
```
