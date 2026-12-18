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
