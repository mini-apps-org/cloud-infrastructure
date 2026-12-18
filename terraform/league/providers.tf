# Credentials come from Application Default Credentials
# (`gcloud auth application-default login`), never a key file.
provider "google" {
  project = var.project_id
  region  = var.region
}
