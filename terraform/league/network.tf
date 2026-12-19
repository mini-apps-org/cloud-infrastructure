# The Ingress's static IP. Cloudflare's A record for be.mvip-league.com points
# here, so releasing it means a new address AND a DNS change -- it is kept
# even while the cluster is deleted (~$7/month idle).
resource "google_compute_global_address" "league" {
  name = "league-service-ip"

  lifecycle {
    prevent_destroy = true
  }
}
