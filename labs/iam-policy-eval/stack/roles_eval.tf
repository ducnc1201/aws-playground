data "aws_caller_identity" "current" {}

# The role behind your SSO session (AWSReservedSSO_AdministratorAccess_...), without the session suffix.
data "aws_iam_session_context" "runner" {
  arn = data.aws_caller_identity.current.arn
}

# Member accounts may read their own organization's id. Used for the aws:PrincipalOrgID scenario.
data "aws_organizations_organization" "this" {}

locals {
  # The runner always uses this session name, so a resource policy can name the exact session ARN.
  session_name = "iameval-run"

  acct = data.aws_caller_identity.current.account_id

  # Trust policy that delegates to the account: "any principal in this account that its own identity
  # policy lets call sts:AssumeRole". The SSO administrator qualifies, a role with no policies does not.
  trust_account_root = {
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${local.acct}:root" }
      Action    = "sts:AssumeRole"
    }]
  }
}

# ---------------------------------------------------------------------------------------------------
# Roles used by the policy evaluation scenarios (A and B). Each has a deliberately tiny permission set.
# ---------------------------------------------------------------------------------------------------

locals {
  eval_roles = {
    nothing          = "no policies at all"
    reader           = "identity policy: s3:GetObject on main and locked"
    resource_only    = "no identity policy; main bucket policy names this role"
    identity_deny    = "identity policy: Allow s3:* on main, plus explicit Deny s3:GetObject"
    bounded          = "identity policy: s3:* on main; boundary: s3:GetObject only"
    bounded_resource = "no identity policy; boundary: s3:GetObject only; main bucket policy grants PutObject"
  }
}

resource "aws_iam_role" "eval" {
  for_each = local.eval_roles

  name                 = "${var.project}-${replace(each.key, "_", "-")}"
  description          = each.value
  assume_role_policy   = jsonencode(local.trust_account_root)
  permissions_boundary = contains(["bounded", "bounded_resource"], each.key) ? aws_iam_policy.boundary_get_only.arn : null
}

# Permissions boundary: the most the bounded roles can ever do, whatever their other policies say.
resource "aws_iam_policy" "boundary_get_only" {
  name        = "${var.project}-boundary-get-only"
  description = "Boundary: s3:GetObject only"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:GetObject"
      Resource = "${aws_s3_bucket.lab["main"].arn}/*"
    }]
  })
}

resource "aws_iam_role_policy" "reader" {
  name = "get-object-main-and-locked"
  role = aws_iam_role.eval["reader"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "s3:GetObject"
      Resource = [
        "${aws_s3_bucket.lab["main"].arn}/*",
        "${aws_s3_bucket.lab["locked"].arn}/*",
      ]
    }]
  })
}

resource "aws_iam_role_policy" "identity_deny" {
  name = "allow-s3-deny-get"
  role = aws_iam_role.eval["identity_deny"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:*"
        Resource = [aws_s3_bucket.lab["main"].arn, "${aws_s3_bucket.lab["main"].arn}/*"]
      },
      {
        Effect   = "Deny"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.lab["main"].arn}/*"
      },
    ]
  })
}

resource "aws_iam_role_policy" "bounded" {
  name = "allow-s3-on-main"
  role = aws_iam_role.eval["bounded"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:*"
      Resource = "${aws_s3_bucket.lab["main"].arn}/*"
    }]
  })
}
