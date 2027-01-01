# The edge: Cloudflare, load balancer, TLS

Each service has its own GCE Ingress (a global external load balancer) on its own static IP,
behind Cloudflare. Per-service hosts, zones and IPs: [README_platform.md](README_platform.md#per-service-names).

```mermaid
flowchart LR
    B(["Browser"])
    E["Cloudflare edge<br/>zone vincentn.dev or mvip-league.com"]
    LB["Google external LB<br/>reserved global IP"]
    HC["Google health checkers<br/>130.211.0.0/22, 35.191.0.0/16"]
    NEG["NEG: pod IPs"]
    APP["app container"]
    PX["cloud-sql-proxy<br/>127.0.0.1:5432"]
    SQL[("Cloud SQL")]

    B -- "TLS 1: public certificate" --> E
    E -- "TLS 2: Cloudflare Origin CA, 443 only" --> LB
    LB --> NEG --> APP
    HC -. "GET /api/v1/health, no Cloudflare" .-> NEG
    APP -- "plaintext inside the pod" --> PX
    PX -- "TLS 3: Google-managed" --> SQL
```

- **Full (strict).** The browser trusts hop 1 through a public CA. Cloudflare trusts hop 2 through
  an Origin CA certificate that Cloudflare issued. That certificate isn't publicly trusted, and
  doesn't need to be: Cloudflare is the load balancer's only client.
- **The load balancer → pod hop is plaintext**, inside Google's network. The app never sees
  `https://`, which is why `BASE_URL` must be the public hostname.

## Things that surprise people

- **`dig` returns Cloudflare IPs, not yours.** With the orange cloud on, that's correct. Seeing the
  load balancer's IP means the proxy is off and the origin is exposed.
- **Health checks bypass Cloudflare.** Google's checkers hit pod IPs directly, so a backend can be
  `UNHEALTHY` while Cloudflare looks fine, and the other way round. The check is copied from the
  `readinessProbe`: change that path and the check follows silently.
- **A wildcard covers one label.** `*.vincentn.dev` matches `recommendations-be.vincentn.dev`, not
  `recommendations.be.vincentn.dev`. Use a hyphen, not a dot.
- **league is a different zone.** `be.mvip-league.com` is in the `mvip-league.com` zone, so the
  `*.vincentn.dev` certificate can't cover it. It has its own Origin certificate and its own copy
  of the zone settings. Reusing the `vincentn.dev` Secret gives a Cloudflare **526** while the pod
  looks healthy.

## Why this shape

| Choice | Instead of | Why |
| --- | --- | --- |
| GCE Ingress | nginx-ingress | Runs outside the cluster: 0m of node CPU. On `vincent-cluster` an in-cluster controller (~100m) couldn't schedule |
| Cloudflare Origin CA certificate | Google-managed certificate | A managed certificate validates by resolving the host to its own load balancer. Behind Cloudflare it resolves to Cloudflare, so it never issues (`FailedNotVisible`). Origin CA needs no validation and lasts 15 years |
| One Ingress per service | One shared Ingress | An Ingress only reaches Services in its own namespace, and one global address backs one forwarding rule. Sharing needs the Gateway API |
| Full (strict) | Flexible or Full | Flexible sends Cloudflare → origin in plaintext. Full accepts any certificate |

## Cloudflare zone settings

Set once per zone (`vincentn.dev`, and again in `mvip-league.com`):

| Setting | Value | Why |
| --- | --- | --- |
| SSL/TLS → Overview | **Full (strict)** | Makes the Origin certificate count |
| SSL/TLS → Edge Certificates → Always Use HTTPS | **On** | The Ingress refuses port 80 (`allow-http: "false"`). Without this a plain-HTTP visitor gets a 520, not a redirect |
| Caching → Cache Rules | `*/api/*` → Bypass cache | A cached authenticated response would leak across users |
| DNS record | **Proxied** (orange cloud) | Keeps the origin IP private |

## Adding a service

```bash
# 1. A GLOBAL address. A regional one is rejected by the gce Ingress.
gcloud compute addresses create <svc>-service-ip --global
gcloud compute addresses describe <svc>-service-ip --global --format='value(address)'

# 2. The Origin certificate into the new namespace (Secrets are per namespace).
kubectl -n <svc> create secret tls <svc>-service-origin-tls --cert=<cert.pem> --key=<key.pem>
openssl x509 -in <cert.pem> -noout -checkhost <host>          # "does match"

# 3. Cloudflare -> DNS -> Add record: A, <name>, the address from step 1, Proxied.

# 4. Deploy, then wait 10-15 min. Re-applying restarts the wait.
make apply SVC=<svc>
kubectl -n <svc> describe ingress <svc>-service | grep backends   # want "HEALTHY"
```

The Ingress gets an address long before it can serve. `HEALTHY` in the backends annotation is the
real signal; still `UNHEALTHY` after ~10 minutes is a real failure.

`kubectl` warns on every apply that `kubernetes.io/ingress.class` is deprecated. Ignore it (see
[README_chart.md](README_chart.md#service-and-ingress)).

## Checking a host, hop by hop

```bash
IP=$(gcloud compute addresses describe <svc>-service-ip --global --format='value(address)')

# hop 2: straight to the load balancer. --insecure is right: your machine doesn't trust Origin CA.
curl -sS --resolve "<host>:443:$IP" --insecure https://<host>/api/v1/health
openssl s_client -connect "$IP:443" -servername <host> </dev/null 2>/dev/null \
  | openssl x509 -noout -issuer                               # Cloudflare Origin SSL CA

# hop 1: through Cloudflare, as a browser
curl -sS https://<host>/api/v1/health
curl -sI http://<host>/api/v1/health | head -1                # 301, never 200
```

## Symptoms

| Symptom | Cause | Fix |
| --- | --- | --- |
| Ingress `ADDRESS` empty for >5 min | No controller took it | Restore `kubernetes.io/ingress.class: "gce"` |
| Cloudflare **525** | No working certificate on 443 yet | Normal until the load balancer is ready. After that, check the TLS Secret exists and matches the host |
| Cloudflare **526** | Certificate doesn't validate | Not an Origin CA certificate, or it doesn't cover the host (league with the `vincentn.dev` one) |
| Cloudflare **520** on http only | Always Use HTTPS is off in that zone | Turn it on |
| Cloudflare **502/504** | Backend `UNHEALTHY` | `describe ingress`; the readiness path must return 200 |
| Backend `UNHEALTHY` forever | Health checkers can't reach the pod | `gcloud compute network-endpoint-groups list` shows the NEG with size 1. A custom firewall must allow `130.211.0.0/22` and `35.191.0.0/16` |
| 404 from the load balancer | Host header didn't match | Rules match the host; a bare IP matches nothing. Use `--resolve` |
| Certificate warning in a browser | The DNS record isn't proxied | Turn the orange cloud on |

## References

- [GKE Ingress](https://docs.cloud.google.com/kubernetes-engine/docs/concepts/ingress) ·
  [Container-native load balancing](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/container-native-load-balancing)
- [Cloudflare Origin CA](https://developers.cloudflare.com/ssl/origin-configuration/origin-ca/) ·
  [Encryption modes](https://developers.cloudflare.com/ssl/origin-configuration/ssl-modes/)
