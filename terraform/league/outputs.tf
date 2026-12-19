output "ingress_ip" {
  description = "league-service-ip: Cloudflare's A record for be.mvip-league.com."
  value       = google_compute_global_address.league.address
}

output "sql_connection_name" {
  description = "cloudSqlProxy.instance in helm/values/league.yaml must equal this."
  value       = google_sql_database_instance.league.connection_name
}

output "league_sql_gsa" {
  description = "GSA annotated on KSA league/league-service."
  value       = google_service_account.league_sql.email
}

output "grafana_gmp_syncer_gsa" {
  description = "GSA annotated on KSA monitoring/default."
  value       = google_service_account.grafana_gmp_syncer.email
}

output "grafana_logs_reader_gsa" {
  description = "GSA annotated on KSA monitoring/grafana."
  value       = google_service_account.grafana_logs_reader.email
}
