# Terraform

The core Terraform concepts, as this repo uses them. The from-zero build is
[league-service/README_infrastructure.md](league-service/README_infrastructure.md).

## The loop

```
write .tf  ──▶  plan  ──▶  apply  ──▶  state updated
   (desired)   (diff: desired vs state vs real)   (real = desired)
```

Terraform compares three things: the **code** (what you want), the **state** (what it last
created), and the **real cloud** (what exists now). `plan` shows the difference, `apply` closes
it. Always read the plan; it's the only preview.

```bash
make tf-init  STACK=league     # download providers, connect to the state bucket
make tf-plan  STACK=league     # preview. Want: "No changes."
make tf-apply STACK=league     # plans again, asks "yes", then changes the cloud
```

## Stacks

A **stack** is one folder = one state = one `apply`. Stacks can't break each other.

| Stack | Holds | State |
| --- | --- | --- |
| `terraform/league` | league's cluster, Cloud SQL, static IP, registry, GSAs + IAM, CI identity | `gs://league-tfstate`, prefix `league` |
| `terraform/shared` | Empty skeleton for CI identity shared by all services | `gs://vincent-mini-apps-tfstate` (deleted: `init` fails until it's moved) |

Files in a stack are split by topic (`cluster.tf`, `sql.tf`, `iam.tf`, `ci.tf`, …). Terraform reads
every `*.tf` in the folder as one configuration; the file names are only for people.

## State

The state is Terraform's record of which real object each resource in the code is. Lose it and
Terraform thinks nothing exists, so the next apply tries to create everything again and hits
`409 already exists`.

| | How it's handled here |
| --- | --- |
| Where | A GCS bucket (`backend.tf`), not on a laptop |
| Who made the bucket | You, by hand. A stack that owned its own state bucket could destroy it |
| Protection | Bucket **versioning**: every state write keeps the previous version, so a bad write can be rolled back |
| Locking | Automatic: the GCS backend holds a lock during plan/apply, so two applies can't run at once |
| Secrets | State stores attribute values in plain text. That's why no password, key or token is ever managed by Terraform |

If the state is lost but the resources exist, **import** them (below) instead of recreating them.

## Providers and authentication

`versions.tf` pins Terraform (`>= 1.17, < 2.0`) and the `hashicorp/google` provider (`~> 8.12`).
`.terraform.lock.hcl` records the exact provider build and is committed, so every machine and CI
use the same one.

`providers.tf` sets only the project and region. Credentials come from **Application Default
Credentials**: `gcloud auth application-default login`. No key files.

## Resources, references and dependencies

```hcl
resource "google_service_account" "deployer" {       # type, local name
  account_id = "league-deployer"
}

resource "google_project_iam_member" "deployer_cluster_viewer" {
  project = var.project_id                             # variable
  role    = "roles/container.clusterViewer"
  member  = google_service_account.deployer.member    # reference -> implicit dependency
}
```

(From `terraform/league/ci.tf`.)

- The **address** is `<type>.<name>`, e.g. `google_service_account.deployer`. It's how the state,
  `plan` output and imports refer to a resource.
- A **reference** to another resource's attribute makes Terraform create that one first. No manual
  ordering needed.
- **`*_iam_member`** adds one member to one role and leaves the others alone. Creating one that
  already exists is a no-op. (`*_iam_policy` would replace every binding on the resource.)

## Variables and outputs

| | In this stack |
| --- | --- |
| **Variables** (`variables.tf`) | `project_id`, `region`, `zone`, `name_cluster` have defaults. `authorized_cidrs` (IPs allowed to reach the cluster's control plane) has none: set it in `terraform.tfvars`, which is git-ignored |
| **Outputs** (`outputs.tf`) | Values other tools need: `ingress_ip`, `sql_connection_name`, `league_sql_gsa`, `workload_identity_provider`, `builder_sa`, `deployer_sa`, `grafana_gmp_syncer_gsa`, `grafana_logs_reader_gsa` |

```bash
terraform -chdir=terraform/league output -raw ingress_ip
```

## Lifecycle rules

| Rule | Used on | Why |
| --- | --- | --- |
| `prevent_destroy = true` | Static IP, Cloud SQL instance and database, WIF pool and provider | Any plan that would delete them fails. Losing them costs an IP change in Cloudflare, data, or a 30-day name block |
| `ignore_changes = [node_count]` | Node pool | `make league-down` scales it to 0 outside Terraform |
| `ignore_changes = [settings[0].activation_policy]` | Cloud SQL | `make league-down` / `league-up` stop and start it |

`ignore_changes` is how Terraform and a manual tool share one attribute without fighting. To
really delete a `prevent_destroy` resource, remove the rule first, in its own commit.

## Drift

**Drift** is the real cloud changing outside Terraform. The next `plan` shows it and `apply`
reverts it. Two kinds seen here:

- **Someone changed it by hand** → put the change in the code, or let `apply` undo it.
- **The API normalises a value** → a diff that never goes away. Example: with backups off, Cloud SQL
  drops `backup_configuration.location`, so `sql.tf` doesn't set it.

A clean stack always plans to `No changes.`; anything else is worth reading.

## Import

An `import` block adopts an object that already exists into the state, with no recreation:

```hcl
import {
  to = google_compute_global_address.league
  id = "projects/vincent-mini-apps-project/global/addresses/league-service-ip"
}
```

`plan` shows `N to import`, `apply` records it. Import blocks are one-shot: delete the file after
the apply. `terraform/league/imports.tf.txt` (git-ignored, local only) keeps the full list for a
lost-state rebuild, with notes on which objects must be imported and which can be recreated.
Rename it to `imports.tf` to use it. Terraform ignores `.txt`.

Some names can't simply be recreated after a delete:

| Name | Blocked for |
| --- | --- |
| Cloud SQL instance `league-app-instance` | Up to 7 days |
| WIF pool `league-github-pool` | 30 days |
| Service accounts | Not blocked, but a recreated one gets a new ID: old keys stop working, and `deleted:serviceAccount:…` leftovers stay in IAM |

## What is not in Terraform

| | Why | Managed by |
| --- | --- | --- |
| The state bucket | A stack mustn't own its own state | `gcloud`, by hand |
| Secret values (DB password, keys, tokens, certificates) | They'd be stored in state in plain text | `kubectl create secret`, `secrets/` |
| Kubernetes objects | No Kubernetes provider; Helm owns them | `make apply` |
| Cloudflare | Rarely changes; keeps a Cloudflare token out of every plan | Dashboard |
| auth and recommendations | Made before Terraform | `gcloud` |

## Who runs what

| | Runs | Needs |
| --- | --- | --- |
| You, locally | `plan`, `apply` | ADC as project Owner |
| CI (`.github/workflows/validate.yaml`) | `fmt -check`, `init -backend=false`, `validate` on both stacks | Nothing: no credentials, no state |

CI only checks that the code is well formed. Nothing applies automatically.

## Quick rules

- Read every plan. Stop at any `destroy` or `must be replaced` you didn't expect.
- Never edit the state by hand. Use `import`, `terraform state mv`, or `terraform state rm`.
- Never put a secret in a `.tf` or `.tfvars` file.
- Run `terraform fmt -recursive` before committing; CI fails without it.
- Keep the Terraform version the same as CI (`1.17.3`) so formatting and the lock file agree.
