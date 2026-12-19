# league-be's release workflow pushes here as the github-actions GSA, which
# holds artifactregistry.writer project-wide (managed in terraform/shared).
resource "google_artifact_registry_repository" "league" {
  repository_id = "league-repository"
  location      = var.region
  format        = "DOCKER"
  description   = "League Repository"
}
