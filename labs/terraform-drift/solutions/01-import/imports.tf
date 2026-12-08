# Solution for exercise 1: the import ids. Try the TODOs yourself first.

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

# <subnet-id>/<route-table-id>. The association id (rtbassoc-...) is not accepted.
import {
  to = aws_route_table_association.a
  id = "${var.ids["subnet_a"]}/${var.ids["rtb"]}"
}

import {
  to = aws_route_table_association.b
  id = "${var.ids["subnet_b"]}/${var.ids["rtb"]}"
}

import {
  to = aws_security_group.app
  id = var.ids["sg"]
}

import {
  to = aws_s3_bucket.artifacts
  id = var.ids["bucket"]
}

# Bucket sub-resources are imported by the bucket name.
import {
  to = aws_s3_bucket_versioning.artifacts
  id = var.ids["bucket"]
}

import {
  to = aws_s3_bucket_public_access_block.artifacts
  id = var.ids["bucket"]
}

import {
  to = aws_iam_role.app
  id = var.ids["role"]
}

# <role-name>:<policy-name>
import {
  to = aws_iam_role_policy.app_read
  id = "${var.ids["role"]}:read-artifacts"
}
