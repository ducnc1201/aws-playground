# ---------------------------------------------------------------------------------------------------
# Target roles for the trust policy scenarios (D). They have no permissions: the only thing being
# tested is whether sts:AssumeRole is let through. Names start with iameval-t-.
# ---------------------------------------------------------------------------------------------------

locals {
  trust_policies = {
    # Trusts the whole account. The caller still needs sts:AssumeRole in its own identity policy.
    root = local.trust_account_root

    # Trusts exactly one principal: the "nothing" role. Not even an administrator can use it.
    only_nothing = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.eval["nothing"].arn }
        Action    = "sts:AssumeRole"
      }]
    }

    # Confused deputy defence: the caller must present the agreed ExternalId.
    external = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.acct}:root" }
        Action    = "sts:AssumeRole"
        Condition = { StringEquals = { "sts:ExternalId" = var.external_id } }
      }]
    }

    # "Anyone in my AWS Organization". Principal * is safe only because of the condition.
    org = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = "sts:AssumeRole"
        Condition = { StringEquals = { "aws:PrincipalOrgID" = data.aws_organizations_organization.this.id } }
      }]
    }

    # Same shape, but for an organization id that is not ours.
    org_wrong = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = "sts:AssumeRole"
        Condition = { StringEquals = { "aws:PrincipalOrgID" = "o-aaaaaaaaaa" } }
      }]
    }

    # Session names must follow a convention, so CloudTrail shows who is behind a shared role.
    session_name = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.acct}:root" }
        Action    = "sts:AssumeRole"
        Condition = { StringLike = { "sts:RoleSessionName" = "alice-*" } }
      }]
    }

    # Requires MFA. A session that did not sign in with MFA has no aws:MultiFactorAuthPresent=true.
    mfa = {
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.acct}:root" }
        Action    = "sts:AssumeRole"
        Condition = { Bool = { "aws:MultiFactorAuthPresent" = "true" } }
      }]
    }
  }
}

resource "aws_iam_role" "trust" {
  for_each = local.trust_policies

  name               = "${var.project}-t-${replace(each.key, "_", "-")}"
  description        = "Trust policy scenario: ${each.key}"
  assume_role_policy = jsonencode(each.value)

  # Two hours, so that asking for 7200 seconds fails only because of role chaining (scenario D11),
  # not because of this setting.
  max_session_duration = 7200
}
