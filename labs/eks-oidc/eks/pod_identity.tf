# Phase 6: pod -> AWS identity with EKS Pod Identity (the in-cluster analogue of GKE Workload Identity).
# Off by default; set enable_pod_identity_demo = true.
#
# Flow: pod's ServiceAccount --(association)--> IAM role, credentials delivered by the
# eks-pod-identity-agent add-on. No OIDC provider per cluster, no annotations on the ServiceAccount.

locals {
  demo = var.enable_pod_identity_demo ? 1 : 0
}

# Bucket name must start with "<project>-lab-" to match the apply role's S3 permissions.
resource "aws_s3_bucket" "demo" {
  count = local.demo

  bucket        = "${var.project}-lab-podid-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_object" "hello" {
  count = local.demo

  bucket  = aws_s3_bucket.demo[0].id
  key     = "hello.txt"
  content = "hello from S3, read by a pod with no static credentials\n"
}

data "aws_iam_policy_document" "pod_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "pod_s3_reader" {
  count = local.demo

  name               = "${var.project}-eks-pod-s3-reader"
  assume_role_policy = data.aws_iam_policy_document.pod_assume.json
}

data "aws_iam_policy_document" "pod_s3_reader" {
  count = local.demo

  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.demo[0].arn]
  }

  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.demo[0].arn}/*"]
  }
}

resource "aws_iam_role_policy" "pod_s3_reader" {
  count = local.demo

  name   = "read-demo-bucket"
  role   = aws_iam_role.pod_s3_reader[0].id
  policy = data.aws_iam_policy_document.pod_s3_reader[0].json
}

resource "aws_eks_pod_identity_association" "s3_reader" {
  count = local.demo

  cluster_name    = aws_eks_cluster.this.name
  namespace       = var.app_namespace
  service_account = "s3-reader"
  role_arn        = aws_iam_role.pod_s3_reader[0].arn

  depends_on = [aws_eks_addon.node_independent]
}
