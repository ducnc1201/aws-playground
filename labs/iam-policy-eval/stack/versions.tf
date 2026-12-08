terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Local state on purpose. Everything here is free (IAM roles, empty S3 buckets) and can be rebuilt in
  # a minute, so this lab does not need the shared state bucket of the eks-oidc lab.
}

provider "aws" {
  region = var.region

  allowed_account_ids = [var.allowed_account_id]

  default_tags {
    tags = {
      project    = var.project
      lab        = "iam-policy-eval"
      managed_by = "terraform"
      ephemeral  = "true"
    }
  }
}
