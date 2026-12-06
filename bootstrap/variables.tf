variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  description = "Name prefix for all resources. IAM policies in this stack scope on this prefix."
  type        = string
  default     = "aws-playground"
}

variable "cluster_name" {
  description = "Name of the (ephemeral) EKS cluster created by the eks/ stack."
  type        = string
  default     = "aws-playground-lab"
}

variable "github_org" {
  description = "GitHub user or organisation that owns the repo."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name (without the owner)."
  type        = string
}

variable "github_environment" {
  description = "GitHub Environment with required reviewers. Gates terraform apply."
  type        = string
  default     = "lab"
}

variable "github_destroy_environment" {
  description = "GitHub Environment WITHOUT reviewers, restricted to the main branch. Used by the nightly destroy."
  type        = string
  default     = "lab-destroy"
}

variable "alert_email" {
  description = "Email address for AWS Budget alerts."
  type        = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 10
}
