locals {
  account_id  = data.aws_caller_identity.current.account_id
  state_arn   = aws_s3_bucket.tfstate.arn
  cluster_arn = "arn:aws:eks:${var.region}:${local.account_id}:cluster/${var.cluster_name}"
}

# ---------------------------------------------------------------------------
# gha-plan: read-only, plus the ability to take/release the S3 state lock
# ---------------------------------------------------------------------------
resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.gha["plan"].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ListState"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
  }

  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_arn}/eks/*"]
  }

  # `terraform plan` takes a lock by writing <key>.tflock, then deletes it.
  statement {
    sid       = "LockOnly"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_arn}/eks/terraform.tfstate.tflock"]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "tfstate-lock"
  role   = aws_iam_role.gha["plan"].id
  policy = data.aws_iam_policy_document.plan_state.json
}

# ---------------------------------------------------------------------------
# gha-apply: can create/destroy exactly what the eks/ stack needs, nothing more
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "apply" {
  statement {
    sid       = "StateRW"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_arn}/eks/*"]
  }

  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
  }

  statement {
    sid       = "NetworkAndEksWorkloads"
    actions   = ["ec2:*", "eks:*", "autoscaling:Describe*"]
    resources = ["*"]
  }

  # Lab-only buckets (e.g. the Pod Identity demo). Name prefix: <project>-lab-*
  statement {
    sid     = "LabBuckets"
    actions = ["s3:*"]
    resources = [
      "arn:aws:s3:::${var.project}-lab-*",
      "arn:aws:s3:::${var.project}-lab-*/*",
    ]
  }

  # Phase 7 (enable_rds_demo): the demo RDS instance. rds:* on "*" is broader than the rest of this policy
  # on purpose: CreateDBInstance is also authorized against the default parameter and option groups
  # (arn:...:pg:default.postgres16), which a name prefix cannot express. The region guardrail below still applies.
  statement {
    sid       = "DemoDatabase"
    actions   = ["rds:*"]
    resources = ["*"]
  }

  # With ManageMasterUserPassword, RDS creates the admin secret using the CALLER's permissions
  # (docs: kms:DescribeKey, secretsmanager:CreateSecret, secretsmanager:TagResource). Limited to the
  # "rds!" secrets that RDS names. Deleting the instance deletes the secret.
  statement {
    sid = "RdsManagedSecret"
    actions = [
      "secretsmanager:CreateSecret", "secretsmanager:TagResource",
      "secretsmanager:DescribeSecret", "secretsmanager:DeleteSecret",
      "secretsmanager:GetResourcePolicy",
    ]
    resources = ["arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:rds!*"]
  }

  # Storage and secret encryption use the AWS-managed keys (aws/rds, aws/secretsmanager),
  # only when the request comes through those services.
  statement {
    sid       = "ManagedKeysViaRdsAndSecrets"
    actions   = ["kms:DescribeKey", "kms:CreateGrant", "kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "rds.${var.region}.amazonaws.com",
        "secretsmanager.${var.region}.amazonaws.com",
      ]
    }
  }

  # IAM: only roles/policies whose names start with <project>-eks-
  statement {
    sid = "ManageEksRoles"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:PassRole",
      "iam:PutRolePolicy", "iam:GetRolePolicy", "iam:DeleteRolePolicy",
      "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-eks-*"]
  }

  # Attaching managed policies is the classic privilege-escalation path,
  # so only an explicit allow-list of policy ARNs may be attached.
  statement {
    sid       = "AttachAllowListedPolicies"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-eks-*"]

    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values = [
        "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy",
        "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
        "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
        "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
        "arn:aws:iam::${local.account_id}:policy/${var.project}-eks-*",
      ]
    }
  }

  statement {
    sid = "ManageEksPolicies"
    actions = [
      "iam:CreatePolicy", "iam:DeletePolicy", "iam:GetPolicy",
      "iam:CreatePolicyVersion", "iam:DeletePolicyVersion",
      "iam:GetPolicyVersion", "iam:ListPolicyVersions", "iam:TagPolicy",
    ]
    resources = ["arn:aws:iam::${local.account_id}:policy/${var.project}-eks-*"]
  }

  # eks/ looks up the CI roles by name to create their cluster access entries.
  statement {
    sid       = "ReadCiRoles"
    actions   = ["iam:GetRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-gha-*"]
  }

  # EKS (node groups, etc.) checks that its service-linked role exists using the CALLER's
  # permissions; without iam:GetRole it fails with "Failed to validate if SLR ... already
  # exists due to missing permissions for 'iam:GetRole'".
  # When the role does not exist yet, IAM authorizes against the path-less ARN
  # (role/AWSServiceRole...), so both ARN forms are needed.
  statement {
    sid     = "ReadServiceLinkedRoles"
    actions = ["iam:GetRole"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/aws-service-role/*",
      "arn:aws:iam::${local.account_id}:role/AWSServiceRole*",
    ]
  }

  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "eks.amazonaws.com",
        "eks-nodegroup.amazonaws.com",
        "autoscaling.amazonaws.com",
        "spot.amazonaws.com",
        "rds.amazonaws.com",
      ]
    }
  }

  # Regional guardrail: nothing outside var.region (global services excluded).
  statement {
    sid         = "DenyOtherRegions"
    effect      = "Deny"
    not_actions = ["iam:*", "sts:*", "organizations:*", "support:*", "budgets:*", "ce:*"]
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
}

resource "aws_iam_policy" "apply" {
  name   = "${var.project}-gha-apply"
  policy = data.aws_iam_policy_document.apply.json
}

resource "aws_iam_role_policy_attachment" "apply" {
  role       = aws_iam_role.gha["apply"].name
  policy_arn = aws_iam_policy.apply.arn
}

# ---------------------------------------------------------------------------
# gha-deploy: push images to ECR and fetch cluster info (K8s rights come from
# an EKS access entry created by the eks/ stack, scoped to one namespace)
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload", "ecr:InitiateLayerUpload",
      "ecr:PutImage", "ecr:UploadLayerPart", "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [aws_ecr_repository.app.arn]
  }

  statement {
    sid       = "DescribeCluster"
    actions   = ["eks:DescribeCluster"]
    resources = [local.cluster_arn]
  }

  # deploy-app.yml looks up the demo database (endpoint, admin secret ARN) when enable_rds_demo is on.
  statement {
    sid       = "DescribeDemoDatabase"
    actions   = ["rds:DescribeDBInstances"]
    resources = ["arn:aws:rds:${var.region}:${local.account_id}:db:${var.project}-lab-demo"]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "ecr-push-and-eks-describe"
  role   = aws_iam_role.gha["deploy"].id
  policy = data.aws_iam_policy_document.deploy.json
}
