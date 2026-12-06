# GitHub Actions -> AWS without long-lived keys.
# This is the AWS counterpart of a GCP Workload Identity Pool + Provider:
#   - the OIDC provider below trusts tokens issued by GitHub
#   - each role's trust policy decides WHICH workflows (by `sub` claim) may assume it

locals {
  repo = "${var.github_org}/${var.github_repo}"

  # Classic prefix is "repo:ORG/REPO"; repos created after 2026-07-15 get an immutable prefix
  # "repo:ORG@<owner-id>/REPO@<repo-id>" (var.github_sub_prefix). A mismatch here shows up in
  # Actions as "Not authorized to perform sts:AssumeRoleWithWebIdentity".
  sub_prefix = coalesce(var.github_sub_prefix, "repo:${local.repo}")

  # `sub` claim formats GitHub puts in the token (after the prefix):
  #   pull_request job              -> <prefix>:pull_request
  #   job with `environment: X`     -> <prefix>:environment:X
  #   job on a branch (no env)      -> <prefix>:ref:refs/heads/BRANCH
  # Never use wildcards like repo:ORG/* - any repo in the org could then assume the role.
  trust_subjects = {
    plan   = ["${local.sub_prefix}:pull_request"]
    apply  = ["${local.sub_prefix}:environment:${var.github_environment}", "${local.sub_prefix}:environment:${var.github_destroy_environment}"]
    deploy = ["${local.sub_prefix}:ref:refs/heads/main"]
  }
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list is no longer required: AWS validates GitHub's certificate chain itself.
}

data "aws_iam_policy_document" "trust" {
  for_each = local.trust_subjects

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

resource "aws_iam_role" "gha" {
  for_each = local.trust_subjects

  name                 = "${var.project}-gha-${each.key}"
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}
