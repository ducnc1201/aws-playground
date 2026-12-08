#!/usr/bin/env bash
# Creates the lab SCP in AWS Organizations and attaches it to the member account.
# Run this from the MANAGEMENT account (profile mgmt-root). It creates no workload resources: an SCP is an
# organization policy, and it is free. The undo is detach.sh.
#
#   bash scp/attach.sh
set -euo pipefail

MGMT_PROFILE="${MGMT_PROFILE:-mgmt-root}"
MEMBER_ACCOUNT_ID="${MEMBER_ACCOUNT_ID:-575936991244}"
NAME="iameval-deny-delete-in-scpzone"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Who am I (must be the management account 636935738545)?"
aws sts get-caller-identity --profile "$MGMT_PROFILE" --query Account --output text

echo "Is the SCP policy type enabled on the root?"
ENABLED=$(aws organizations list-roots --profile "$MGMT_PROFILE" \
  --query "Roots[0].PolicyTypes[?Type=='SERVICE_CONTROL_POLICY'].Status | [0]" --output text)
if [ "$ENABLED" != "ENABLED" ]; then
  echo "SCPs are not enabled on this organization (status: $ENABLED). Enable them first, once:"
  echo "  aws organizations enable-policy-type --profile $MGMT_PROFILE --root-id <root id> --policy-type SERVICE_CONTROL_POLICY"
  exit 1
fi

POLICY_ID=$(aws organizations list-policies --profile "$MGMT_PROFILE" --filter SERVICE_CONTROL_POLICY \
  --query "Policies[?Name=='$NAME'].Id | [0]" --output text)
if [ "$POLICY_ID" = "None" ]; then
  POLICY_ID=$(aws organizations create-policy --profile "$MGMT_PROFILE" --type SERVICE_CONTROL_POLICY \
    --name "$NAME" --description "iam-policy-eval lab: deny s3:DeleteObject on iameval-*-scpzone" \
    --content "file://$HERE/deny-delete-in-scpzone.json" --query Policy.PolicySummary.Id --output text)
  echo "Created SCP $POLICY_ID"
else
  echo "SCP already exists: $POLICY_ID"
fi

aws organizations attach-policy --profile "$MGMT_PROFILE" --policy-id "$POLICY_ID" --target-id "$MEMBER_ACCOUNT_ID" \
  && echo "Attached $POLICY_ID to account $MEMBER_ACCOUNT_ID" \
  || echo "(already attached? check: aws organizations list-policies-for-target --target-id $MEMBER_ACCOUNT_ID --filter SERVICE_CONTROL_POLICY)"
echo "SCP changes can take a few minutes to take effect. Then run: python3 runner/run.py --only C"
