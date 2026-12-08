# Exercise 3d: the app team now owns the IAM role in their own stack. Stop managing it here WITHOUT
# deleting it. This is the declarative, reviewable version of `terraform state rm`: it shows up in the plan
# as "will no longer be managed by Terraform" and goes through code review like any other change.

removed {
  from = aws_iam_role_policy.app_read

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_role.app

  lifecycle {
    destroy = false
  }
}
