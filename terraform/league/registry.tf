# league-be's release workflow pushes here as league-builder (ci.tf), which
# holds artifactregistry.writer on this repository only.
resource "google_artifact_registry_repository" "league" {
  repository_id = "league-repository"
  location      = var.region
  format        = "DOCKER"
  description   = "League Repository"
}
