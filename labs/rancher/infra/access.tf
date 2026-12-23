# How you reach the nodes: through an EC2 Instance Connect Endpoint. SSH goes to AWS over HTTPS, AWS checks your
# IAM login, and the endpoint connects to the node inside the VPC. So it works from any network, your address does
# not matter, and no port is open to the internet. The endpoint is free.

resource "aws_security_group" "endpoint" {
  name        = "rancher-lab-endpoint"
  description = "EC2 Instance Connect Endpoint of the Rancher lab"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "rancher-lab-endpoint" }
}

resource "aws_vpc_security_group_egress_rule" "endpoint_to_nodes" {
  security_group_id            = aws_security_group.endpoint.id
  description                  = "SSH to the nodes"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_ssh" {
  security_group_id            = aws_security_group.lab.id
  description                  = "SSH from the Instance Connect Endpoint"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.endpoint.id
}

resource "aws_ec2_instance_connect_endpoint" "this" {
  subnet_id          = aws_subnet.public.id
  security_group_ids = [aws_security_group.endpoint.id]
  preserve_client_ip = false
  tags               = { Name = "rancher-lab" }
}

# --- Files for the tools ---------------------------------------------------------------------------
# Terraform knows the instances, so it writes the SSH settings and the Ansible inventory. destroy deletes both.

locals {
  ssh_hosts = join("\n", [for name, node in aws_instance.node : "Host ${name}\n  HostName ${node.id}"])
}

resource "local_file" "ssh_config" {
  filename        = "${path.module}/../ssh_config"
  file_permission = "0644"

  content = <<-EOT
    # Written by terraform apply. Used by Ansible and by the scripts.
    ${local.ssh_hosts}
    Host *
      User ubuntu
      IdentityFile ${trimsuffix(var.ssh_public_key_path, ".pub")}
      IdentitiesOnly yes
      # The tunnel. %h is the instance ID.
      ProxyCommand env AWS_PROFILE=$${AWS_PROFILE:-aws-playground} aws ec2-instance-connect open-tunnel --instance-id %h --region ${var.region}
      # Only post-quantum key exchange (see "SSH and post-quantum" in the README). Ubuntu 24.04 offers the last one.
      KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
      StrictHostKeyChecking accept-new
      UserKnownHostsFile ~/.ssh/rancher-lab-known_hosts
      ConnectTimeout 30
      ServerAliveInterval 15
      LogLevel ERROR
  EOT
}

resource "local_file" "inventory" {
  filename        = "${path.module}/../ansible/inventory.yml"
  file_permission = "0644"

  content = yamlencode({
    all = {
      vars = {
        ansible_ssh_common_args = "-F '${abspath(local_file.ssh_config.filename)}'"
        rancher_hostname        = "rancher.${aws_instance.node["management"].public_ip}.sslip.io"
      }
      hosts = { management = { private_ip = aws_instance.node["management"].private_ip } }
      children = {
        downstream = {
          hosts = { for n in ["server", "worker"] : n => { private_ip = aws_instance.node[n].private_ip } }
        }
      }
    }
  })
}
