# league's own Cloud SQL instance, imported from gcloud (it was live as
# db-custom-2-8192 with backups + PITR), then cut to the minimum cost.
#
# The app reaches it through the cloud-sql-proxy sidecar over the public IP,
# authorised by roles/cloudsql.client on league-sql (iam.tf), so there is no
# authorized network and no VPC peering.
#
# The postgres password is deliberately NOT managed here: any google_sql_user
# with a password would put it in state. It lives only in the
# league-service-secrets Kubernetes Secret.
resource "google_sql_database_instance" "league" {
  name             = "league-app-instance"
  region           = var.region
  database_version = "POSTGRES_18"

  # Terraform-side guard; settings.deletion_protection_enabled below is the
  # API-side one. Both have to be off before the instance can be deleted.
  deletion_protection = true

  settings {
    edition = "ENTERPRISE"
    # Shared-core: ~1/4 the price of db-custom-2-8192, no SLA. Changing tier
    # is in place (restart). Next step up: db-custom-1-3840.
    tier              = "db-g1-small"
    availability_type = "ZONAL"
    pricing_plan      = "PER_USE"

    # PD_SSD stays: changing disk_type recreates the instance (data loss),
    # and a disk can never shrink -- hence the autoresize cap.
    disk_type             = "PD_SSD"
    disk_size             = 10
    disk_autoresize       = true
    disk_autoresize_limit = 20

    deletion_protection_enabled = true
    retain_backups_on_delete    = true
    enable_dataplex_integration = true

    location_preference {
      zone = "asia-southeast1-c"
    }

    # Backups off by choice (cost). PITR requires backups, so it must be off
    # too. Turning backups back on costs well under $1/month at this size.
    # No `location`: with backups off the API drops it, so it diffs forever.
    backup_configuration {
      enabled                        = false
      start_time                     = "11:00"
      point_in_time_recovery_enabled = false

      backup_retention_settings {
        retained_backups = 7
        retention_unit   = "COUNT"
      }
    }

    # With automated backups off, this is the only backup: taken if the
    # instance is ever deleted, kept 30 days. Costs nothing until then.
    final_backup_config {
      enabled        = true
      retention_days = 30
    }

    database_flags {
      name  = "cloudsql.iam_authentication"
      value = "on"
    }

    ip_configuration {
      ipv4_enabled   = true
      ssl_mode       = "ENCRYPTED_ONLY"
      server_ca_mode = "GOOGLE_MANAGED_CAS_CA"
    }

    maintenance_window {
      update_track = "canary"
    }

    password_validation_policy {
      enable_password_policy      = true
      complexity                  = "COMPLEXITY_DEFAULT"
      min_length                  = 8
      disallow_username_substring = true
    }
  }

  lifecycle {
    prevent_destroy = true
    # `make league-down` / `league-up` flip this between NEVER and ALWAYS.
    ignore_changes = [settings[0].activation_policy]
  }
}

# league's data. Imported once the instance was running (the API refuses to
# read databases on a stopped instance). Destroying it drops the data.
resource "google_sql_database" "league_backend" {
  name      = "league-backend"
  instance  = google_sql_database_instance.league.name
  charset   = "UTF8"
  collation = "en_US.UTF8"

  lifecycle {
    prevent_destroy = true
  }
}
