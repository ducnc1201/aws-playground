#!/usr/bin/env bash
# Destroy everything, then ask AWS (not the Terraform state) whether anything billable is left.
set -euo pipefail
LAB="$(cd "$(dirname "$0")/.." && pwd)"
export AWS_PROFILE="${AWS_PROFILE:-aws-playground}" AWS_PAGER=""
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
terraform -chdir="$LAB/infra" destroy "$@"
rm -f ~/.ssh/rancher-lab-known_hosts
F="Name=tag:lab,Values=rancher"
echo "Left in AWS (all should be 0):"
echo "  instances: $(aws ec2 describe-instances --filters "$F" Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down --query 'length(Reservations[].Instances[])')"
echo "  volumes:   $(aws ec2 describe-volumes --filters "$F" --query 'length(Volumes)')"
echo "  VPCs:      $(aws ec2 describe-vpcs --filters "$F" --query 'length(Vpcs)')"
