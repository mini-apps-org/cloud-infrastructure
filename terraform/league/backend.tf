# The bucket is created by hand, not by Terraform: a stack that owned its own
# state bucket could destroy it. Versioning is on -- it is the undo for a bad
# state write.
terraform {
  backend "gcs" {
    bucket = "vincent-mini-apps-tfstate"
    prefix = "league"
  }
}
