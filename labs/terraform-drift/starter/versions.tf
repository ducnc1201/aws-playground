terraform {
  # 1.7+ for removed blocks and for_each in import blocks; the repo standardises on 1.10+.
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Local state in work/ (gitignored). The resources are free and the lab can be rebuilt in minutes.
}

provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = ["575936991244"]

  # No default_tags on purpose: the hand-made resources carry their own tags, and default_tags would show
  # up as a change on every imported resource (see "tags vs tags_all" in the README).
}
