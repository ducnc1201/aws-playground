output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  value = aws_eks_cluster.this.endpoint
}

output "kubernetes_version" {
  value = aws_eks_cluster.this.version
}

output "update_kubeconfig" {
  description = "Run this (as an identity listed in admin_principal_arns) to get kubectl access."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${aws_eks_cluster.this.name}"
}

output "pod_identity_demo_bucket" {
  value = var.enable_pod_identity_demo ? aws_s3_bucket.demo[0].bucket : null
}

output "rds_demo" {
  description = "Endpoint and users of the demo database (null when disabled). Contains no secret."
  value = var.enable_rds_demo ? {
    identifier = aws_db_instance.demo[0].identifier
    endpoint   = aws_db_instance.demo[0].address
    port       = aws_db_instance.demo[0].port
    database   = local.db_name
    app_user   = local.db_app_user
    other_user = local.db_other_user
  } : null
}
