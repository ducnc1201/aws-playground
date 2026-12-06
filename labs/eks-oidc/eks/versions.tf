terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # `bucket` is supplied at init time so it never lives in git:
  #   terraform init -backend-config=backend.hcl        (local)
  #   terraform init -backend-config="bucket=..."        (CI)
  backend "s3" {
    key          = "eks/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  allowed_account_ids = var.allowed_account_id == null ? null : [var.allowed_account_id]

  default_tags {
    tags = {
      project    = var.project
      stack      = "eks"
      managed_by = "terraform"
      ephemeral  = "true"
    }
  }
}

data "aws_caller_identity" "current" {}
