# Exercise 1: one import block per hand-made resource.
#
# `to` is the address the resource will have in Terraform. Keep these addresses: the checker and exercise 3
# expect them. `id` is what the provider needs to find the resource. Most are the AWS id, a few are not:
# fill in the TODOs. The "Import" section at the bottom of each resource's page in the AWS provider docs
# gives the format.
#
# Then run:  terraform plan -generate-config-out=generated.tf

import {
  to = aws_vpc.this
  id = var.ids["vpc"]
}

import {
  to = aws_subnet.a
  id = var.ids["subnet_a"]
}

import {
  to = aws_subnet.b
  id = var.ids["subnet_b"]
}

import {
  to = aws_internet_gateway.this
  id = var.ids["igw"]
}

import {
  to = aws_route_table.public
  id = var.ids["rtb"]
}

import {
  to = aws_route_table_association.a
  id = "TODO" # not the association id. Hint: built from two ids you already have.
}

import {
  to = aws_route_table_association.b
  id = "TODO"
}

import {
  to = aws_security_group.app
  id = var.ids["sg"]
}

import {
  to = aws_s3_bucket.artifacts
  id = var.ids["bucket"]
}

import {
  to = aws_s3_bucket_versioning.artifacts
  id = "TODO" # Hint: versioning is not a resource of its own in AWS. What identifies it?
}

import {
  to = aws_s3_bucket_public_access_block.artifacts
  id = "TODO"
}

import {
  to = aws_iam_role.app
  id = var.ids["role"]
}

import {
  to = aws_iam_role_policy.app_read
  id = "TODO" # an inline policy lives inside a role. Hint: two names joined by a colon.
}
