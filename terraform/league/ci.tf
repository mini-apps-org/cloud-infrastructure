# league's own CI identity, so this stack builds the cluster AND what deploys
# to it. auth/recommendations keep the gcloud-made github-pool, gke-deployer
# and github-actions, which this stack never touches.

locals {
  github_org = "mini-apps-org"
}

# A deleted pool's ID is blocked for 30 days.
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "league-github-pool"
  display_name              = "league: GitHub Actions"

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "league-github"
  display_name                       = "league: GitHub OIDC"

  attribute_condition = "assertion.repository in ['${local.github_org}/league-be', '${local.github_org}/cloud-infrastructure']"

  # Composite attributes let one binding require two claims at once.
  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repo_ref"      = "assertion.repository+'@'+assertion.ref"      # deployer: repo + branch
    "attribute.repo_ref_type" = "assertion.repository+'@'+assertion.ref_type" # builder: repo + "tag"
  }

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  pool_principal_set = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}"
}

# --- Image builds: league-be tag releases push to league-repository only.

resource "google_service_account" "builder" {
  account_id   = "league-builder"
  display_name = "league: image builds from league-be tags"
}

resource "google_artifact_registry_repository_iam_member" "builder_writer" {
  location   = google_artifact_registry_repository.league.location
  repository = google_artifact_registry_repository.league.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.builder.member
}

resource "google_service_account_iam_member" "builder_workload_identity" {
  service_account_id = google_service_account.builder.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.pool_principal_set}/attribute.repo_ref_type/${local.github_org}/league-be@tag"
}

# --- Deploys: deploy-service.yaml on cloud-infrastructure's master only.
# IAM only lets it reach the cluster; what it may change inside is the
# Kubernetes RBAC in k8s/deployer-rbac/league.yaml.

resource "google_service_account" "deployer" {
  account_id   = "league-deployer"
  display_name = "league: deploys from cloud-infrastructure master"
}

# get + connect: get-credentials and the DNS endpoint. No workload rights.
resource "google_project_iam_member" "deployer_cluster_viewer" {
  project = var.project_id
  role    = "roles/container.clusterViewer"
  member  = google_service_account.deployer.member
}

# The tag -> digest check before helm runs.
resource "google_artifact_registry_repository_iam_member" "deployer_reader" {
  location   = google_artifact_registry_repository.league.location
  repository = google_artifact_registry_repository.league.name
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.deployer.member
}

resource "google_service_account_iam_member" "deployer_workload_identity" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.pool_principal_set}/attribute.repo_ref/${local.github_org}/cloud-infrastructure@refs/heads/master"
}
