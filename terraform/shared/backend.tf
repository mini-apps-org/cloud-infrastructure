# Separate state from league on purpose: CI for all three services goes
# through what this stack manages, so nothing done to league can touch it.
terraform {
  backend "gcs" {
    bucket = "vincent-mini-apps-tfstate"
    prefix = "shared"
  }
}
