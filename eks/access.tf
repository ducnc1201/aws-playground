# Who can talk to the Kubernetes API. IAM identity -> EKS access entry -> access policy.
# (Replaces the old aws-auth ConfigMap.)

# CI roles are created by bootstrap/; look them up by name to avoid cross-stack state coupling.
data "aws_iam_role" "gha_apply" {
  name = "${var.project}-gha-apply"
}

data "aws_iam_role" "gha_deploy" {
  name = "${var.project}-gha-deploy"
}

locals {
  cluster_admins = merge(
    { gha_apply = data.aws_iam_role.gha_apply.arn },
    { for i, arn in var.admin_principal_arns : "admin-${i}" => arn },
  )
}

# Cluster admins: the apply role (so CI can create the namespace and tidy load balancers
# before a destroy) plus any humans listed in var.admin_principal_arns.
resource "aws_eks_access_entry" "admin" {
  for_each = local.cluster_admins

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admin" {
  for_each = local.cluster_admins

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.admin[each.key].principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# The deploy role may only administer ONE namespace. It cannot create namespaces or touch kube-system.
resource "aws_eks_access_entry" "deploy" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = data.aws_iam_role.gha_deploy.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "deploy" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.deploy.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"

  access_scope {
    type       = "namespace"
    namespaces = [var.app_namespace]
  }
}
