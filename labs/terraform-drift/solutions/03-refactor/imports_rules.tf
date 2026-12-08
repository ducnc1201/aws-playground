# Exercise 3c: the security group rules become resources of their own. Their import id is the rule id
# (sgr-...). Find them with:
#   aws ec2 describe-security-group-rules --filters Name=group-id,Values=<sg id> \
#     --query 'SecurityGroupRules[].[SecurityGroupRuleId,IsEgress,FromPort,CidrIpv4]' --output table
# (create.sh also saved them in ids.auto.tfvars.json.)

import {
  to = aws_vpc_security_group_ingress_rule.https
  id = var.ids["sgr_https"]
}

import {
  to = aws_vpc_security_group_ingress_rule.postgres
  id = var.ids["sgr_postgres"]
}

import {
  to = aws_vpc_security_group_egress_rule.all
  id = var.ids["sgr_egress"]
}
