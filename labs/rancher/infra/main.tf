# Three instances in one public subnet. No NAT gateway, no load balancer, no EIP, no hosted zone.
#
#   management   RKE2 + Rancher (the "local" cluster)
#   server       downstream cluster: etcd + control plane + worker
#   worker       downstream cluster: worker

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  nodes = {
    management = { type = var.management_instance_type, disk = 30 }
    server     = { type = var.server_instance_type, disk = 20 }
    worker     = { type = var.worker_instance_type, disk = 20 }
  }
}

# --- Network ---------------------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block           = "10.60.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "rancher-lab" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "rancher-lab" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = "10.60.1.0/24"
  availability_zone       = var.availability_zone
  map_public_ip_on_launch = true
  tags                    = { Name = "rancher-lab-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "rancher-lab-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# --- Firewall --------------------------------------------------------------------------------------

resource "aws_security_group" "lab" {
  name        = "rancher-lab"
  description = "Rancher lab nodes"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "rancher-lab" }
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.lab.id
  description       = "Images, packages, Rancher agents dialing out"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "between_nodes" {
  security_group_id            = aws_security_group.lab.id
  description                  = "Node to node on private addresses (API server, kubelet, flannel, etcd)"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.lab.id
}

# The nodes and the Rancher agents use the same URL as your browser, which resolves to the PUBLIC address of
# the management node. That traffic arrives from the nodes' public addresses, so the "between_nodes" rule
# above does not match it.
resource "aws_vpc_security_group_ingress_rule" "nodes_to_rancher" {
  for_each = local.nodes

  security_group_id = aws_security_group.lab.id
  description       = "${each.key} node to the Rancher URL"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "${aws_instance.node[each.key].public_ip}/32"
}

# --- Instances -------------------------------------------------------------------------------------

resource "aws_key_pair" "lab" {
  key_name   = "rancher-lab"
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "aws_instance" "node" {
  for_each = local.nodes

  ami                    = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type          = each.value.type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.lab.id]
  key_name               = aws_key_pair.lab.key_name

  # No IAM role: nothing in this lab calls an AWS API, so there are no credentials to steal.
  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = each.value.disk
    encrypted   = true
  }

  # A shutdown from inside the instance terminates it, which also deletes the disk and frees the address.
  # One-time Spot instances always do that, and AWS rejects the setting for them (UnsupportedOperation).
  # On-demand instances only stop by default, so they need it.
  instance_initiated_shutdown_behavior = var.use_spot ? null : "terminate"
  user_data                            = <<-SH
    #!/bin/bash
    hostnamectl set-hostname ${each.key}
    shutdown -h +${var.auto_terminate_minutes} "rancher lab: automatic termination"
  SH

  dynamic "instance_market_options" {
    for_each = var.use_spot ? [1] : []
    content {
      market_type = "spot"
      spot_options {
        spot_instance_type             = "one-time"
        instance_interruption_behavior = "terminate"
      }
    }
  }

  tags        = { Name = "rancher-lab-${each.key}" }
  volume_tags = { Name = "rancher-lab-${each.key}", project = "aws-playground", lab = "rancher" }

  lifecycle {
    # A new Ubuntu image must not replace running nodes in the middle of the lab.
    ignore_changes = [ami]
  }

  depends_on = [aws_route_table_association.public]
}
