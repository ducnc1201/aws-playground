#!/usr/bin/env bash
# Exercise 2: people change things outside Terraform. Each change below has a story in the README that tells
# you whether to revert it or accept it into the code.
#
#   bash clickops/drift.sh
set -euo pipefail

export AWS_PROFILE="${AWS_PROFILE:-aws-playground}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS="$HERE/../work/ids.auto.tfvars.json"
[ -f "$IDS" ] || { echo "Missing $IDS. Run clickops/create.sh first." >&2; exit 1; }

id() { python3 -c "import json,sys; print(json.load(open('$IDS'))['ids']['$1'])"; }
VPC=$(id vpc); SG=$(id sg); RTB=$(id rtb); BUCKET=$(id bucket); ROLE=$(id role)

echo "1. On-call opens SSH to the world for debugging"
aws ec2 authorize-security-group-ingress --group-id "$SG" --ip-permissions \
  '[{"IpProtocol":"tcp","FromPort":22,"ToPort":22,"IpRanges":[{"CidrIp":"0.0.0.0/0","Description":"temp debug"}]}]' >/dev/null

echo "2. The platform team takes over the security group (owner tag)"
aws ec2 create-tags --resources "$SG" --tags Key=owner,Value=platform-team

echo "3. Someone suspends bucket versioning to save money"
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Suspended

echo "4. The default route is deleted during an incident"
aws ec2 delete-route --route-table-id "$RTB" --destination-cidr-block 0.0.0.0/0

echo "5. The app team lets the role write artifacts too"
aws iam put-role-policy --role-name "$ROLE" --policy-name read-artifacts --policy-document \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"s3:GetObject\",\"s3:PutObject\"],\"Resource\":\"arn:aws:s3:::$BUCKET/*\"}]}"

echo "6. A subnet appears that nobody can explain"
aws ec2 create-subnet --vpc-id "$VPC" --cidr-block 10.42.99.0/24 --availability-zone us-east-1a \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=tfdrift-rogue},{Key=lab,Value=tf-drift}]" \
  --query Subnet.SubnetId --output text

echo
echo "Six changes made outside Terraform. Now find them (README, exercise 2)."
