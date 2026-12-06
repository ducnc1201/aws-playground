# GitHub Actions -> AWS without long-lived keys.
# This is the AWS counterpart of a GCP Workload Identity Pool + Provider:
#   - the OIDC provider below trusts tokens issued by GitHub
#   - each role's trust policy decides WHICH workflows (by `sub` claim) may assume it

locals {
  repo = "${var.github_org}/${var.github_repo}"

  # `sub` claim formats GitHub puts in the token:
  #   pull_request job              -> repo:ORG/REPO:pull_request
  #   job with `environment: X`     -> repo:ORG/REPO:environment:X
  #   job on a branch (no env)      -> repo:ORG/REPO:ref:refs/heads/BRANCH
  # Never use wildcards like repo:ORG/* - any repo in the org could then assume the role.
  trust_subjects = {
    plan   = ["repo:${local.repo}:pull_request"]
    apply  = ["repo:${local.repo}:environment:${var.github_environment}", "repo:${local.repo}:environment:${var.github_destroy_environment}"]
    deploy = ["repo:${local.repo}:ref:refs/heads/main"]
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
