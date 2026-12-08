# The runner (../runner/run.py) reads this with `terraform output -json`.

output "lab" {
  description = "Everything the runner needs"
  value = {
    account_id   = local.acct
    region       = var.region
    runner_role  = data.aws_iam_session_context.runner.issuer_arn
    org_id       = data.aws_organizations_organization.this.id
    session_name = local.session_name
    external_id  = var.external_id
    buckets      = { for k, b in aws_s3_bucket.lab : k => b.bucket }
    eval_roles   = { for k, r in aws_iam_role.eval : k => r.arn }
    trust_roles  = { for k, r in aws_iam_role.trust : k => r.arn }
  }
}
