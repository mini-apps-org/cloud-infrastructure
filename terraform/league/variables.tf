variable "project_id" {
  description = "GCP project that hosts league."
  type        = string
  default     = "vincent-mini-apps-project"
}

variable "region" {
  description = "Region for Cloud SQL, Artifact Registry and the provider default."
  type        = string
  default     = "asia-southeast1"
}

variable "zone" {
  description = "Zone of league-cluster. The Makefile and CI expect this exact zone."
  type        = string
  default     = "asia-southeast1-a"
}

variable "name_cluster" {
  description = "Name of league's GKE cluster. The Makefile, CI and docs hard-code league-cluster: change them together."
  type        = string
  default     = "league-cluster"
}

variable "authorized_cidrs" {
  description = "CIDRs allowed to reach the control plane's IP endpoint (your home IP as x.x.x.x/32). Set in the git-ignored terraform.tfvars."
  type        = list(string)
}