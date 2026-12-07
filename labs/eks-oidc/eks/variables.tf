variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "aws-playground"
}

variable "allowed_account_id" {
  description = "Safety guard: Terraform refuses to run against any other AWS account. null = no check."
  type        = string
  default     = null
}

variable "cluster_name" {
  type    = string
  default = "aws-playground-lab"
}

variable "kubernetes_version" {
  description = <<-EOT
    EKS minor version, e.g. "1.34". null = the newest version AWS offers by default.
    Stay on a version in STANDARD support: extended support costs 6x ($0.60/hr vs $0.10/hr).
    List versions: aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,status]' --output table
  EOT
  type        = string
  default     = null
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "node_instance_types" {
  description = "Several similar types improves Spot availability."
  type        = list(string)
  default     = ["t3.medium", "t3a.medium"]
}

variable "node_min_size" {
  type    = number
  default = 1
}

variable "node_desired_size" {
  type    = number
  default = 2
}

variable "node_max_size" {
  type    = number
  default = 2
}

variable "admin_principal_arns" {
  description = <<-EOT
    IAM role/user ARNs that get cluster-admin via EKS access entries (e.g. your IAM Identity Center
    admin role). The AWS root user cannot be used as an access-entry principal.
  EOT
  type        = list(string)
  default     = []
}

variable "public_access_cidrs" {
  description = "CIDRs allowed to reach the public API endpoint. GitHub-hosted runners need 0.0.0.0/0; auth is still IAM."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "app_namespace" {
  description = "Namespace the deploy role may manage."
  type        = string
  default     = "demo"
}

variable "enable_pod_identity_demo" {
  description = "Phase 6: create an S3 bucket + IAM role + Pod Identity association for ServiceAccount s3-reader."
  type        = bool
  default     = false
}

variable "enable_rds_demo" {
  description = <<-EOT
    Phase 7: create a db.t4g.micro RDS for PostgreSQL instance (Single-AZ, 20 GB) with IAM database
    authentication, so the demo app can log in with a token instead of a password. Needs
    enable_pod_identity_demo = true. Adds about 10 minutes to apply. Free only if the account's plan covers it.
  EOT
  type        = bool
  default     = false
}
