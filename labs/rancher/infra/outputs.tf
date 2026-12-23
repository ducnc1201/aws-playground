output "private_ips" {
  value = { for k, n in aws_instance.node : k => n.private_ip }
}

# sslip.io is a public DNS service that answers <anything>.<ip>.sslip.io with <ip>. It saves a domain and a
# hosted zone. The Rancher docs suggest it for proofs of concept.
output "rancher_hostname" {
  value = "rancher.${aws_instance.node["management"].public_ip}.sslip.io"
}

output "rancher_url" {
  value = "https://rancher.${aws_instance.node["management"].public_ip}.sslip.io"
}
