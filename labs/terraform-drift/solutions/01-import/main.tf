# Solution for exercise 1: generated.tf after clean-up.
#
# What changed from the generated file:
#   - attributes left at their defaults or computed by AWS removed (owner_id, arn, ipv6 settings, ...)
#   - hard-coded ids replaced by references (vpc_id = aws_vpc.this.id), so Terraform knows the order
#   - the bucket name built from the account id instead of a literal
#   - JSON policies kept as jsonencode() so they diff cleanly
# The test: `terraform plan` must still say "13 to import, 0 to add, 0 to change, 0 to destroy".

data "aws_caller_identity" "current" {}

locals {
  tags = {
    lab   = "tf-drift"
    owner = "alice"
  }
}

# --- Network -------------------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block           = "10.42.0.0/16"
  enable_dns_hostnames = true
  tags                 = merge(local.tags, { Name = "tfdrift-vpc" })
}

resource "aws_subnet" "a" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = "10.42.1.0/24"
  availability_zone = "us-east-1a"
  tags              = merge(local.tags, { Name = "tfdrift-public-a" })
}

resource "aws_subnet" "b" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = "10.42.2.0/24"
  availability_zone = "us-east-1b"
  tags              = merge(local.tags, { Name = "tfdrift-public-b" })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "tfdrift-igw" })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(local.tags, { Name = "tfdrift-public" })
}

resource "aws_route_table_association" "a" {
  subnet_id      = aws_subnet.a.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "b" {
  subnet_id      = aws_subnet.b.id
  route_table_id = aws_route_table.public.id
}

# --- Security group (inline rules, as the generator writes them) ---------------------------------

resource "aws_security_group" "app" {
  name        = "tfdrift-app"
  description = "App servers" # changing this forces a NEW security group: never "fix" it casually
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from anywhere"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Postgres inside the VPC"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.42.0.0/16"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.tags, { Name = "tfdrift-app" })
}

# --- Bucket --------------------------------------------------------------------------------------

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

# --- IAM -----------------------------------------------------------------------------------------

resource "aws_iam_role" "app" {
  name        = "tfdrift-app-role"
  description = "App servers read build artifacts"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "app_read" {
  name = "read-artifacts"
  role = aws_iam_role.app.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:GetObject"
      Resource = "${aws_s3_bucket.artifacts.arn}/*"
    }]
  })
}
