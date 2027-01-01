# Grafana on league-cluster (docs/league-service/README_monitoring.md §1): one GSA reads
# metrics for the data source syncer, one reads Cloud Logging for Grafana.

resource "google_service_account" "grafana_gmp_syncer" {
  account_id   = "grafana-gmp-syncer"
  display_name = "Grafana: GMP data source syncer (league-cluster)"
}

resource "google_project_iam_member" "grafana_gmp_syncer" {
  for_each = toset([
    "roles/monitoring.viewer",
    "roles/iam.serviceAccountTokenCreator",
  ])

  project = var.project_id
  role    = each.value
  member  = google_service_account.grafana_gmp_syncer.member
}

# The syncer runs as the namespace's default KSA.
resource "google_service_account_iam_member" "grafana_gmp_syncer_workload_identity" {
  service_account_id = google_service_account.grafana_gmp_syncer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[monitoring/default]"
}

resource "google_service_account" "grafana_logs_reader" {
  account_id   = "grafana-logs-reader"
  display_name = "Grafana: read Cloud Logging (league-cluster)"
}

resource "google_project_iam_member" "grafana_logs_reader_logging_viewer" {
  project = var.project_id
  role    = "roles/logging.viewer"
  member  = google_service_account.grafana_logs_reader.member
}

resource "google_service_account_iam_member" "grafana_logs_reader_workload_identity" {
  service_account_id = google_service_account.grafana_logs_reader.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[monitoring/grafana]"
}
