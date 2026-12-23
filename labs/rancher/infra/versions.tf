terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  # Local state on purpose: this lab lives for a few hours and is then destroyed.
  # Do not delete terraform.tfstate while the instances are running.
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.allowed_account_id]

  default_tags {
    tags = {
      project    = "aws-playground"
      lab        = "rancher"
      managed_by = "terraform"
      ephemeral  = "true"
    }
  }
}
