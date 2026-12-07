# GitHub Actions -> AWS without long-lived keys.
# This is the AWS counterpart of a GCP Workload Identity Pool + Provider:
#   - the OIDC provider below trusts tokens issued by GitHub
#   - each role's trust policy decides WHICH workflows (by `sub` claim) may assume it
#
# The login, step by step (diagram and troubleshooting: README, "How GitHub Actions logs in to AWS (OIDC)"):
#   1. a job with `permissions: id-token: write` asks GitHub for a token with audience sts.amazonaws.com
#   2. configure-aws-credentials sends it to AWS: sts:AssumeRoleWithWebIdentity(role ARN, token)
#   3. AWS verifies the token's signature through the OIDC provider resource below
#   4. AWS evaluates the ROLE'S TRUST POLICY (data.aws_iam_policy_document.trust below): `aud` must equal
#      sts.amazonaws.com and `sub` must equal one of the strings in local.trust_subjects
#   5. on a match AWS returns temporary credentials for that one role; otherwise
#      "Not authorized to perform sts:AssumeRoleWithWebIdentity"
# What the role may do afterwards is a different policy: see iam_policies.tf.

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
  #
  # One role per purpose. The map key becomes the role name suffix (aws-playground-gha-<key>).
  trust_subjects = {
    # terraform-pr.yml, job plan-eks (runs on pull requests, read-only role)
    plan = ["${local.sub_prefix}:pull_request"]
    # terraform-apply.yml (`environment: lab`) and nightly-destroy.yml (`environment: lab-destroy`)
    apply = ["${local.sub_prefix}:environment:${var.github_environment}", "${local.sub_prefix}:environment:${var.github_destroy_environment}"]
    # deploy-app.yml: NO `environment:` on its jobs, so the sub is the branch. Adding one would change the sub
    # and this trust would stop matching.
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

    # Who the token was minted FOR. Must match what configure-aws-credentials asks GitHub for.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Who is ASKING: the repo and job context. This is the check that keeps other repos, branches and
    # environments out. StringEquals (never StringLike with a wildcard) so only the exact strings pass.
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
