variable "region" {
  description = "Region for the S3 buckets. IAM itself is global."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Prefix for every resource name. The SCP in scp/ matches buckets named iameval-*-scpzone, so change both together."
  type        = string
  default     = "iameval"
}

variable "allowed_account_id" {
  description = "Terraform refuses to run against any other account. This is the member account, never the management account."
  type        = string
  default     = "575936991244"
}

variable "external_id" {
  description = "The sts:ExternalId required by the iameval-t-external role. It is not a secret (see the README)."
  type        = string
  default     = "iameval-ext-4821"
}
