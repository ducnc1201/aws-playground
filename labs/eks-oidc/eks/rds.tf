# Phase 7: pod -> database with no password in the app. RDS for PostgreSQL with IAM database authentication.
# Off by default; set enable_rds_demo = true (needs enable_pod_identity_demo = true).
#
# RDS does not accept an OIDC token itself. The chain is:
#   pod --(Pod Identity)--> IAM role --(rds-db:connect)--> signs a 15 minute login token --> PostgreSQL
# The token is a SigV4-presigned URL that the app sends as the password over TLS. The database user has no
# password at all (it is a member of the rds_iam role), so a stolen password cannot exist.
#
# Cost: db.t4g.micro, Single-AZ, 20 GB gp2 is what the AWS Free plan / 12-month Free Tier covers. Whether THIS
# account gets that for free depends on its plan; otherwise it is about $0.016/hr + $2.3/month of storage.
# The instance lives in this (ephemeral) stack, so every destroy removes it. No snapshot is kept.

locals {
  rds           = var.enable_rds_demo ? 1 : 0
  db_identifier = "${var.project}-lab-demo" # deploy-app.yml looks the instance up by this name
  db_name       = "demo"
  db_app_user   = "app_iam"   # may log in with a token: the role's policy allows exactly this user
  db_other_user = "other_iam" # IAM-enabled too, but the role's policy does NOT allow it (for the "denied" demo)
}

resource "aws_db_subnet_group" "demo" {
  count = local.rds

  name       = local.db_identifier
  subnet_ids = aws_subnet.public[*].id # two AZs are required; the instance is still Single-AZ
}

# Only the cluster's security group (nodes, and therefore pods) may reach PostgreSQL. No public access.
resource "aws_security_group" "db" {
  count = local.rds

  name        = "${local.db_identifier}-db"
  description = "PostgreSQL from the EKS cluster security group only"
  vpc_id      = aws_vpc.this.id
}

resource "aws_vpc_security_group_ingress_rule" "db_from_cluster" {
  count = local.rds

  security_group_id            = aws_security_group.db[0].id
  referenced_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL from EKS nodes and pods"
}

resource "aws_db_instance" "demo" {
  count = local.rds

  identifier     = local.db_identifier
  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp2"
  storage_encrypted = true

  db_name  = local.db_name
  username = "dbadmin"

  # RDS creates and owns the admin password in Secrets Manager (secret "rds!db-..."). It never appears in
  # Terraform state or in this repo, and the secret is deleted together with the instance.
  manage_master_user_password = true

  iam_database_authentication_enabled = true

  db_subnet_group_name   = aws_db_subnet_group.demo[0].name
  vpc_security_group_ids = [aws_security_group.db[0].id]
  publicly_accessible    = false
  multi_az               = false

  # Lab settings: no backups (so no backup storage), nothing kept on destroy.
  backup_retention_period = 0
  skip_final_snapshot     = true
  deletion_protection     = false
  apply_immediately       = true

  lifecycle {
    precondition {
      condition     = var.enable_pod_identity_demo
      error_message = "enable_rds_demo needs enable_pod_identity_demo = true: the pod's role is created there."
    }
  }
}

# ---------------------------------------------------------------------------
# Who may do what. Two separate pod identities, so the app never holds the admin password.
# ---------------------------------------------------------------------------

# 1. The app's role (the existing s3-reader ServiceAccount) may sign a login token for ONE database user.
#    The ARN uses the instance's immutable resource id (db-XXXX), not its name.
data "aws_iam_policy_document" "pod_db_connect" {
  count = local.rds

  statement {
    actions = ["rds-db:connect"]
    resources = [
      "arn:aws:rds-db:${var.region}:${data.aws_caller_identity.current.account_id}:dbuser:${aws_db_instance.demo[0].resource_id}/${local.db_app_user}",
    ]
  }
}

resource "aws_iam_role_policy" "pod_db_connect" {
  count = local.rds

  name   = "connect-demo-db"
  role   = aws_iam_role.pod_s3_reader[0].id
  policy = data.aws_iam_policy_document.pod_db_connect[0].json
}

# 2. A one-shot Job (ServiceAccount db-init) reads the admin secret to create the IAM-enabled database users.
#    This is the only identity that can read it.
resource "aws_iam_role" "pod_db_init" {
  count = local.rds

  name               = "${var.project}-eks-pod-db-init"
  assume_role_policy = data.aws_iam_policy_document.pod_assume.json
}

data "aws_iam_policy_document" "pod_db_init" {
  count = local.rds

  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.demo[0].master_user_secret[0].secret_arn]
  }
}

resource "aws_iam_role_policy" "pod_db_init" {
  count = local.rds

  name   = "read-db-admin-secret"
  role   = aws_iam_role.pod_db_init[0].id
  policy = data.aws_iam_policy_document.pod_db_init[0].json
}

resource "aws_eks_pod_identity_association" "db_init" {
  count = local.rds

  cluster_name    = aws_eks_cluster.this.name
  namespace       = var.app_namespace
  service_account = "db-init"
  role_arn        = aws_iam_role.pod_db_init[0].arn

  depends_on = [aws_eks_addon.node_independent]
}
