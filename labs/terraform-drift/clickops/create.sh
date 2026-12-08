#!/usr/bin/env bash
# Simulates click-ops: builds a small environment by hand with the AWS CLI, the way someone would in the
# console. None of it is in Terraform yet; exercise 1 brings it under Terraform control.
# (The project prefers IaC for real work. Making resources by hand here is the point of the exercise.)
#
# Everything is free: a VPC, two subnets, an internet gateway, a route table, a security group, an empty
# versioned S3 bucket and an IAM role with an inline policy. No NAT gateway, no instances.
#
#   bash clickops/create.sh
set -euo pipefail

export AWS_PROFILE="${AWS_PROFILE:-aws-playground}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
EXPECTED_ACCOUNT="${EXPECTED_ACCOUNT:-575936991244}"
LAB_TAG="tf-drift"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$HERE/../work"

ACCT=$(aws sts get-caller-identity --query Account --output text)
if [ "$ACCT" != "$EXPECTED_ACCOUNT" ]; then
  echo "Signed in to account $ACCT, expected $EXPECTED_ACCOUNT. Stopping." >&2
  exit 1
fi

EXISTING=$(aws ec2 describe-vpcs --filters "Name=tag:lab,Values=$LAB_TAG" --query 'Vpcs[0].VpcId' --output text)
if [ "$EXISTING" != "None" ]; then
  echo "The lab VPC already exists ($EXISTING). Run: python3 clickops/cleanup.py, then try again." >&2
  exit 1
fi

tags() { # resource-type name
  echo "ResourceType=$1,Tags=[{Key=Name,Value=$2},{Key=lab,Value=$LAB_TAG},{Key=owner,Value=alice}]"
}

echo "Creating the network..."
VPC=$(aws ec2 create-vpc --cidr-block 10.42.0.0/16 --tag-specifications "$(tags vpc tfdrift-vpc)" \
  --query Vpc.VpcId --output text)
aws ec2 wait vpc-available --vpc-ids "$VPC"
aws ec2 modify-vpc-attribute --vpc-id "$VPC" --enable-dns-hostnames '{"Value":true}'

SUBNET_A=$(aws ec2 create-subnet --vpc-id "$VPC" --cidr-block 10.42.1.0/24 --availability-zone us-east-1a \
  --tag-specifications "$(tags subnet tfdrift-public-a)" --query Subnet.SubnetId --output text)
SUBNET_B=$(aws ec2 create-subnet --vpc-id "$VPC" --cidr-block 10.42.2.0/24 --availability-zone us-east-1b \
  --tag-specifications "$(tags subnet tfdrift-public-b)" --query Subnet.SubnetId --output text)

IGW=$(aws ec2 create-internet-gateway --tag-specifications "$(tags internet-gateway tfdrift-igw)" \
  --query InternetGateway.InternetGatewayId --output text)
aws ec2 attach-internet-gateway --internet-gateway-id "$IGW" --vpc-id "$VPC"

RTB=$(aws ec2 create-route-table --vpc-id "$VPC" --tag-specifications "$(tags route-table tfdrift-public)" \
  --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id "$RTB" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW" >/dev/null
aws ec2 associate-route-table --route-table-id "$RTB" --subnet-id "$SUBNET_A" >/dev/null
aws ec2 associate-route-table --route-table-id "$RTB" --subnet-id "$SUBNET_B" >/dev/null

echo "Creating the security group..."
SG=$(aws ec2 create-security-group --group-name tfdrift-app --description "App servers" --vpc-id "$VPC" \
  --tag-specifications "$(tags security-group tfdrift-app)" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$SG" --ip-permissions '[
  {"IpProtocol":"tcp","FromPort":443,"ToPort":443,"IpRanges":[{"CidrIp":"0.0.0.0/0","Description":"HTTPS from anywhere"}]},
  {"IpProtocol":"tcp","FromPort":5432,"ToPort":5432,"IpRanges":[{"CidrIp":"10.42.0.0/16","Description":"Postgres inside the VPC"}]}
]' >/dev/null

rule_id() { # port, or "egress"
  if [ "$1" = "egress" ]; then
    aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$SG" \
      --query 'SecurityGroupRules[?IsEgress==`true`].SecurityGroupRuleId | [0]' --output text
  else
    aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$SG" \
      --query "SecurityGroupRules[?IsEgress==\`false\` && FromPort==\`$1\`].SecurityGroupRuleId | [0]" --output text
  fi
}
SGR_HTTPS=$(rule_id 443)
SGR_POSTGRES=$(rule_id 5432)
SGR_EGRESS=$(rule_id egress)

echo "Creating the bucket..."
BUCKET="tfdrift-$ACCT-artifacts"
aws s3api create-bucket --bucket "$BUCKET" >/dev/null
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
aws s3api put-bucket-tagging --bucket "$BUCKET" \
  --tagging "TagSet=[{Key=Name,Value=tfdrift-artifacts},{Key=lab,Value=$LAB_TAG},{Key=owner,Value=alice}]"

echo "Creating the IAM role..."
ROLE="tfdrift-app-role"
aws iam create-role --role-name "$ROLE" --description "App servers read build artifacts" \
  --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}' \
  --tags "Key=lab,Value=$LAB_TAG" "Key=owner,Value=alice" >/dev/null
aws iam put-role-policy --role-name "$ROLE" --policy-name read-artifacts --policy-document \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"s3:GetObject\",\"Resource\":\"arn:aws:s3:::$BUCKET/*\"}]}"

mkdir -p "$WORK"
cat > "$WORK/ids.auto.tfvars.json" <<JSON
{
  "ids": {
    "vpc": "$VPC",
    "subnet_a": "$SUBNET_A",
    "subnet_b": "$SUBNET_B",
    "igw": "$IGW",
    "rtb": "$RTB",
    "sg": "$SG",
    "sgr_https": "$SGR_HTTPS",
    "sgr_postgres": "$SGR_POSTGRES",
    "sgr_egress": "$SGR_EGRESS",
    "bucket": "$BUCKET",
    "role": "$ROLE"
  }
}
JSON

echo
echo "Done. Created by hand (not in Terraform):"
sed -n '/"ids"/,/}/p' "$WORK/ids.auto.tfvars.json" | sed '1d;$d'
echo
echo "The ids are saved in work/ids.auto.tfvars.json, so the import blocks can use var.ids[\"...\"]."
