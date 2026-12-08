# Three empty buckets (free). They are the "resource" in every evaluation scenario.
#   main     most scenarios: identity policies, a resource policy, boundaries
#   locked   its bucket policy has an explicit Deny for one role
#   scpzone  the SCP in scp/ denies s3:DeleteObject here, even for AdministratorAccess

locals {
  buckets = {
    main    = "${var.project}-${data.aws_caller_identity.current.account_id}-main"
    locked  = "${var.project}-${data.aws_caller_identity.current.account_id}-locked"
    scpzone = "${var.project}-${data.aws_caller_identity.current.account_id}-scpzone"
  }
}

resource "aws_s3_bucket" "lab" {
  for_each = local.buckets

  bucket        = each.value
  force_destroy = true # the runner leaves test objects behind; destroy must not fail on them
}

resource "aws_s3_bucket_public_access_block" "lab" {
  for_each = aws_s3_bucket.lab

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# One readable object per bucket so a GetObject can succeed. (A missing key would answer 403 or 404
# depending on ListBucket, which would blur the lesson.)
resource "aws_s3_object" "hello" {
  for_each = aws_s3_bucket.lab

  bucket  = each.value.id
  key     = "hello.txt"
  content = "hello from ${each.key}\n"
}

# ---------------------------------------------------------------------------------------------------
# Resource-based policies (bucket policies)
# ---------------------------------------------------------------------------------------------------

resource "aws_s3_bucket_policy" "main" {
  bucket = aws_s3_bucket.lab["main"].id

  # The public access block must exist first, or the policy put can race with it.
  depends_on = [aws_s3_bucket_public_access_block.lab]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # A1/A4: a resource policy that names the role ARN is enough on its own (same account).
        Sid       = "RoleArnAloneIsEnough"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.eval["resource_only"].arn }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.lab["main"].arn}/*"
      },
      {
        # A5: naming the account ROOT does not grant anything to a role by itself. It only lets the
        # account's own identity policies do the granting.
        Sid       = "AccountRootDelegatesToIdentityPolicies"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.lab["main"].arn}/*"
      },
      {
        # A7: this Allow exists to show that an explicit Deny in the role's own identity policy still wins.
        Sid       = "AllowThatAnIdentityDenyOverrides"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.eval["identity_deny"].arn }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.lab["main"].arn}/*"
      },
      {
        # B3: the grant names the ROLE ARN, so the permissions boundary still limits it.
        Sid       = "GrantToRoleArnIsLimitedByBoundary"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.eval["bounded_resource"].arn }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.lab["main"].arn}/by-role-arn/*"
      },
      {
        # B4: the grant names the SESSION ARN, which a boundary does not limit.
        Sid    = "GrantToSessionArnIsNotLimitedByBoundary"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:sts::${data.aws_caller_identity.current.account_id}:assumed-role/${aws_iam_role.eval["bounded_resource"].name}/${local.session_name}"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.lab["main"].arn}/by-session-arn/*"
      },
    ]
  })
}

resource "aws_s3_bucket_policy" "locked" {
  bucket     = aws_s3_bucket.lab["locked"].id
  depends_on = [aws_s3_bucket_public_access_block.lab]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # A6: the reader role's identity policy allows GetObject here, and this Deny still wins.
        Sid       = "ExplicitDenyInResourcePolicy"
        Effect    = "Deny"
        Principal = { AWS = aws_iam_role.eval["reader"].arn }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.lab["locked"].arn}/*"
      },
    ]
  })
}
