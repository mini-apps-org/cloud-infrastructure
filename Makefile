# Deploy helpers for the Helm chart in this repo (helm/mini-app-service, one
# values file per service). Images are built in the service repos
# (../recommendations-be, ../auth-be, ../league/league-be).
#
#   make apply              # recommendations
#   make apply SVC=auth     # auth-service
#   make apply SVC=league   # league-service
#
# Once CI deploys (.github/workflows/deploy-*.yaml), merging to master is the
# normal path; `make apply` is for a laptop deploy or an emergency.

SVC ?= recommendations

NS     := $(SVC)
# Also the Helm release name -- load-bearing: it is the KSA name in the
# Workload Identity member ...svc.id.goog[<ns>/<svc>-service].
DEPLOY := $(SVC)-service
CHART  := helm/mini-app-service
VALUES := helm/values/$(SVC).yaml
KNS    := kubectl -n $(NS)
HELM   := helm -n $(NS)

ifeq ($(wildcard $(VALUES)),)
  $(error unknown SVC "$(SVC)" -- try recommendations, auth or league)
endif

# SVC selects a CLUSTER, not just a namespace: auth and recommendations share
# vincent-cluster, league has its own. kubectl follows whichever context is
# current and says nothing about it, so without this guard
# `make apply SVC=league` on a vincent-cluster context deploys league into the
# shared cluster -- where it cannot schedule anyway, leaving a Pending pod and
# a confusing 5-minute rollout timeout.
ZONE := asia-southeast1-a
CLUSTER_auth            := vincent-cluster
CLUSTER_recommendations := vincent-cluster
CLUSTER_league          := league-cluster
CLUSTER := $(CLUSTER_$(SVC))

.DEFAULT_GOAL := help

.PHONY: help
help: ## List targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) \
	  | awk 'BEGIN{FS=":.*## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# Every kubectl target depends on this. Not in `help` on purpose -- it is a
# precondition, not something you run.
.PHONY: check-context
check-context:
	@ctx=$$(kubectl config current-context 2>/dev/null) || { \
	  echo "no current kubectl context" >&2; exit 1; }; \
	case "$$ctx" in \
	  *_$(CLUSTER)) ;; \
	  *) echo "SVC=$(SVC) expects cluster $(CLUSTER), but the current context is:" >&2; \
	     echo "  $$ctx" >&2; \
	     echo "switch with:" >&2; \
	     echo "  gcloud container clusters get-credentials $(CLUSTER) --zone $(ZONE)" >&2; \
	     exit 1;; \
	esac

# kubectl diff exits 1 whenever there IS a difference, hence `|| true`.
.PHONY: diff
diff: check-context ## Preview changes against the live cluster
	helm template $(DEPLOY) $(CHART) -n $(NS) -f $(VALUES) | kubectl diff -f - || true

# No separate apply-config any more: the chart's checksum/config annotation
# rolls the pods whenever the rendered ConfigMap data changes.
.PHONY: apply
apply: check-context ## helm upgrade --install and wait
	$(HELM) upgrade --install $(DEPLOY) $(CHART) -f $(VALUES) --wait --timeout 5m
	$(KNS) rollout status deploy/$(DEPLOY) --timeout=5m

.PHONY: restart
restart: check-context ## Bounce the pods
	$(KNS) rollout restart deploy/$(DEPLOY)
	$(KNS) rollout status deploy/$(DEPLOY) --timeout=5m

.PHONY: status
status: check-context ## Wait on the current rollout
	$(KNS) rollout status deploy/$(DEPLOY) --timeout=5m

# helm rollback, not `kubectl rollout undo`: it also restores the ConfigMap and
# keeps Helm's record true. Follow it with a `git revert` of the values change,
# or the next CI deploy re-applies it.
.PHONY: rollback
rollback: check-context ## Roll back to the previous Helm revision
	$(HELM) rollback $(DEPLOY) --wait --timeout 5m
	$(KNS) rollout status deploy/$(DEPLOY) --timeout=5m

.PHONY: history
history: check-context ## Helm revisions for this service
	$(HELM) history $(DEPLOY)

.PHONY: ps
ps: check-context ## Show pods
	@$(KNS) get pods -l app=$(DEPLOY) -o wide

.PHONY: logs
logs: check-context ## Tail the app container
	$(KNS) logs -f deploy/$(DEPLOY) -c $(DEPLOY) --tail=100

.PHONY: logs-proxy
logs-proxy: check-context ## Tail the cloud-sql-proxy sidecar
	$(KNS) logs -f deploy/$(DEPLOY) -c cloud-sql-proxy --tail=100

.PHONY: events
events: check-context ## Pod events -- read this first on a failure
	@$(KNS) describe pod -l app=$(DEPLOY) | sed -n '/^Events/,$$p'

# All three services are ClusterIP behind their own Ingress, so health goes
# through the public host.
HEALTH_URL_auth            := https://auth.vincentn.dev
HEALTH_URL_recommendations := https://recommendations-be.vincentn.dev
HEALTH_URL_league          := https://be.mvip-league.com
HEALTH_URL ?= $(HEALTH_URL_$(SVC))

.PHONY: health
health: ## curl /api/v1/health on HEALTH_URL
	@curl -fsS '$(HEALTH_URL)/api/v1/health'; printf '\n'

# Park league-cluster between working sessions to cut cost. Always league,
# whatever SVC is, and no check-context: gcloud addresses the cluster by name,
# and the one kubectl call pins --context itself.
#
# Order is load-bearing. The app reaches Cloud SQL through the cloud-sql-proxy
# sidecar, so it goes down before the DB and comes up after it -- otherwise the
# pod crash-loops until the instance is RUNNABLE. `sql instances patch` blocks
# until the operation finishes, which is what makes the up order hold.
#
# Down stops the node (~$8/mo, spot) and Cloud SQL compute (the bulk). The GKE
# management fee, the Ingress forwarding rule, the static IP and SQL storage
# keep billing; nothing is deleted. While down, be.mvip-league.com and
# monitoring.mvip-league.com return 502.
PROJECT        := vincent-mini-apps-project
LEAGUE_POOL    := gcloud container clusters resize league-cluster --node-pool default-pool \
                    --zone $(ZONE) --project $(PROJECT) --quiet --num-nodes
LEAGUE_SQL     := gcloud sql instances patch league-app-instance \
                    --project $(PROJECT) --quiet --activation-policy
LEAGUE_CONTEXT := gke_$(PROJECT)_$(ZONE)_league-cluster

.PHONY: league-down
league-down: ## Stop league: node pool -> 0, then Cloud SQL
	$(LEAGUE_POOL) 0
	$(LEAGUE_SQL) NEVER

# Spot capacity can be briefly unavailable; if the resize fails, rerun later.
.PHONY: league-up
league-up: ## Start league: Cloud SQL, then node pool -> 1, wait, health
	$(LEAGUE_SQL) ALWAYS
	$(LEAGUE_POOL) 1
	kubectl --context $(LEAGUE_CONTEXT) -n league rollout status deploy/league-service --timeout=10m
	@curl -fsS '$(HEALTH_URL_league)/api/v1/health'; printf '\n'

# Terraform, one stack at a time: league (its cloud resources) or shared (CI
# identity for all three services). Apply is local only -- CI just validates.
STACK ?= league
TF    := terraform -chdir=terraform/$(STACK)

ifeq ($(wildcard terraform/$(STACK)/versions.tf),)
  $(error unknown STACK "$(STACK)" -- try league or shared)
endif

.PHONY: tf-init
tf-init: ## terraform init for STACK=league|shared
	$(TF) init

.PHONY: tf-plan
tf-plan: ## terraform plan for STACK=league|shared
	$(TF) plan

.PHONY: tf-apply
tf-apply: ## terraform apply for STACK=league|shared (asks to confirm)
	$(TF) apply
