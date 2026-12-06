terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# Credentials come from the environment, e.g. AWS_PROFILE=aws-playground
provider "aws" {
  region = var.region

  # Guard against applying to the wrong account (e.g. the management account).
  allowed_account_ids = var.allowed_account_id == null ? null : [var.allowed_account_id]

  default_tags {
    tags = {
      project    = var.project
      stack      = "bootstrap"
      managed_by = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
