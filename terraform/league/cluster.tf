# league-cluster (docs/league-service/README_infrastructure.md). Name, location and networking are
# fixed for the cluster's life.

resource "google_container_cluster" "league" {
  name     = var.name_cluster
  location = var.zone # zonal: regional = 3x nodes, outside the free tier

  # No default pool (needs GKE >= 1.36.4-gke.1469000); the pool is managed below.
  initial_node_count = 0

  # To delete: set false and apply first. Delete the Ingress before the cluster.
  deletion_protection = true

  networking_mode = "VPC_NATIVE" # required by the NEG annotation
  ip_allocation_policy {}

  release_channel {
    channel = "REGULAR" # native sidecar needs >= 1.29
  }

  # Required, or the Cloud SQL proxy authenticates as the node and is rejected.
  workload_identity_config {
    workload_pool = local.workload_pool
  }

  # Lets GitHub Actions reach the control plane (authorized by IAM, not IP).
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }
  }

  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.authorized_cidrs
      content {
        cidr_block = cidr_blocks.value
      }
    }
  }

  # Backs PodMonitoring and Grafana's GMP data source.
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = true
    }
  }
}

resource "google_container_node_pool" "default" {
  name     = "default-pool" # make league-down/up resize this name
  cluster  = google_container_cluster.league.id
  location = var.zone

  node_count = 1

  # Default compute SA and scopes, as before; pods get Workload Identity instead.
  node_config {
    machine_type = "e2-medium"
    spot         = true # no 24h cap, unlike preemptible
    disk_type    = "pd-standard"
    disk_size_gb = 30

    workload_metadata_config {
      mode = "GKE_METADATA" # Workload Identity on the nodes
    }
  }

  lifecycle {
    ignore_changes = [node_count] # make league-down scales to 0
  }
}
