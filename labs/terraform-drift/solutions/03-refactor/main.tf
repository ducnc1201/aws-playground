# Solution for exercise 3: the same infrastructure, reorganised. `terraform plan` must show
# 0 to add, 0 to change, 0 to destroy (moves, imports and "forget" are fine; replacements are not).
#
# Files: main.tf (this), moved.tf, removed.tf, imports_rules.tf, modules/network/.
# This assumes exercise 2 is done: the security group's owner tag is platform-team, the role policy was
# handed over (see removed.tf).

data "aws_caller_identity" "current" {}

locals {
  tags = {
    lab   = "tf-drift"
    owner = "alice"
  }
}

# --- Network, now a module with for_each subnets ---------------------------------------------------

module "network" {
  source = "./modules/network"

  name       = "tfdrift"
  cidr_block = "10.42.0.0/16"
  subnets = {
    a = { cidr = "10.42.1.0/24", az = "us-east-1a" }
    b = { cidr = "10.42.2.0/24", az = "us-east-1b" }
  }
  tags = local.tags
}

# --- Security group: no inline rules any more ------------------------------------------------------
# With no ingress/egress blocks at all, Terraform stops managing inline rules (it does NOT delete them).
# The rules are now separate resources, imported in imports_rules.tf. Never mix both styles on one group:
# each would keep removing what the other adds.

resource "aws_security_group" "app" {
  name        = "tfdrift-app"
  description = "App servers"
  vpc_id      = module.network.vpc_id
  tags        = merge(local.tags, { Name = "tfdrift-app", owner = "platform-team" })
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS from anywhere"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "postgres" {
  security_group_id = aws_security_group.app.id
  description       = "Postgres inside the VPC"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = module.network.cidr_block
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.app.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- Bucket (unchanged) ----------------------------------------------------------------------------

resource "aws_s3_bucket" "artifacts" {
  bucket = "tfdrift-${data.aws_caller_identity.current.account_id}-artifacts"
  tags   = merge(local.tags, { Name = "tfdrift-artifacts" })
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket                  = aws_s3_bucket.artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# The IAM role and its policy are gone from this file: see removed.tf.
