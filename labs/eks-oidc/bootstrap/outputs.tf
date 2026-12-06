output "state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "ecr_repository_name" {
  value = aws_ecr_repository.app.name
}

output "gha_role_arns" {
  description = "Set these as GitHub repository variables (see README)."
  value = {
    AWS_PLAN_ROLE_ARN   = aws_iam_role.gha["plan"].arn
    AWS_APPLY_ROLE_ARN  = aws_iam_role.gha["apply"].arn
    AWS_DEPLOY_ROLE_ARN = aws_iam_role.gha["deploy"].arn
  }
}

output "github_variables" {
  description = "Everything the workflows read from `vars.*`."
  value = {
    TF_STATE_BUCKET     = aws_s3_bucket.tfstate.bucket
    ECR_REPOSITORY      = aws_ecr_repository.app.name
    AWS_PLAN_ROLE_ARN   = aws_iam_role.gha["plan"].arn
    AWS_APPLY_ROLE_ARN  = aws_iam_role.gha["apply"].arn
    AWS_DEPLOY_ROLE_ARN = aws_iam_role.gha["deploy"].arn
  }
}
