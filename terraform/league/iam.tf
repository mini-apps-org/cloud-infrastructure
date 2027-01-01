# league-service's identity. The cloud-sql-proxy sidecar runs as KSA
# league/league-service, which Workload Identity maps to this GSA.
#
# Only *_iam_member resources here: *_iam_binding / *_iam_policy are
# authoritative and would strip the same role from auth-sql,
# recommendations-sql and everything else in the project.

locals {
  workload_pool = "${var.project_id}.svc.id.goog"
}

resource "google_service_account" "league_sql" {
  account_id   = "league-sql"
  display_name = "league service Cloud SQL client"
}

resource "google_project_iam_member" "league_sql_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = google_service_account.league_sql.member
}

# The KSA name is the Helm release name (Makefile: DEPLOY := $(SVC)-service).
resource "google_service_account_iam_member" "league_sql_workload_identity" {
  service_account_id = google_service_account.league_sql.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[league/league-service]"
}
