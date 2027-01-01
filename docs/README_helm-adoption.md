# Adopting a live service into Helm

Use this when a service's objects exist in the cluster but weren't created by Helm. `make apply`
then fails with `invalid ownership metadata`. Adoption hands the existing objects to the release
in place, with no recreation.

**Background.** Until commit `1f2535c` each service was plain YAML in `k8s/<svc>-service/`,
applied with `kubectl apply -k`. The chart renders the same objects; the only differences are
Helm's metadata labels and the `checksum/config` annotation. league is on Helm. auth and
recommendations were never adopted. Their cluster no longer exists, so a rebuild installs them
fresh, and this runbook only applies if they're restored with `kubectl`.

**Never `helm uninstall` a live service to undo an adoption.** It deletes the Deployment, Service
and Ingress: a full outage, and the load balancer is rebuilt.

## Steps

```bash
SVC=auth                       # auth | recommendations | league
NS=$SVC REL=$SVC-service
CLUSTER=vincent-cluster        # league-cluster for league
```

**1. Right cluster, Secrets present.** Helm has no context guard of its own.

```bash
gcloud container clusters get-credentials $CLUSTER --zone asia-southeast1-a --dns-endpoint
kubectl config current-context                     # ends in _$CLUSTER
kubectl -n $NS get secret $REL-secrets $REL-origin-tls
```

**2. Is anything live?**

```bash
kubectl -n $NS get deploy,svc,ingress,sa,configmap -l app.kubernetes.io/name=$REL
```

Nothing listed → nothing to adopt. Go to step 4; everything shows as new.

**3. Mark the objects as owned by the release.** Metadata only: no restart, no traffic impact.

```bash
for obj in serviceaccount/$REL configmap/$REL-config deployment/$REL service/$REL ingress/$REL; do
  kubectl -n $NS label    $obj app.kubernetes.io/managed-by=Helm --overwrite
  kubectl -n $NS annotate $obj meta.helm.sh/release-name=$REL meta.helm.sh/release-namespace=$NS --overwrite
done
```

Leave the namespace and both Secrets unmarked.

**4. Preview.**

```bash
helm template $REL helm/mini-app-service -n $NS -f helm/values/$SVC.yaml | kubectl diff -f -
```

For an adopted service, expect only:
- two new labels (`app.kubernetes.io/instance`, `helm.sh/chart`) on each object;
- a changed `last-applied-configuration` annotation;
- `checksum/config` on the Deployment's pod template.

**Anything else** (image, port, env, resources, selector) means the values file differs from
what's live. Fix the values file, not the cluster.

**5. Install.**

```bash
make apply SVC=$SVC
```

The new `checksum/config` rolls the pods once. With `1/0` (auth, recommendations) expect 30–60 s
of 502s; with league's `0/1` there's no gap. If Helm 4 reports a server-side-apply field
conflict, nothing changed: check step 4, and re-run with `--force-conflicts` only if the
conflict is on identical values.

**6. Verify.**

```bash
helm -n $NS list                     # STATUS deployed
kubectl -n $NS get pods              # 2/2 Running
make health SVC=$SVC
kubectl -n $NS get ingress $REL      # same address as before; Cloudflare needs nothing
```

From now on Helm is the only writer. A later `kubectl apply` on these objects is overwritten by
the next `helm upgrade`, and makes `helm rollback` wrong.

## Rolling back

`make rollback SVC=$SVC` (`helm rollback`) restores the pods **and** the ConfigMap, and keeps
Helm's record true. `kubectl rollout undo` does neither. Once CI deploys the service, also
`git revert` the values change, or the next deploy re-applies it.
