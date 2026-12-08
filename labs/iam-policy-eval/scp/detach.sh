#!/usr/bin/env bash
# Undo attach.sh: detach the lab SCP from the member account and delete it. Run from the MANAGEMENT account.
#
#   bash scp/detach.sh
set -euo pipefail

MGMT_PROFILE="${MGMT_PROFILE:-mgmt-root}"
MEMBER_ACCOUNT_ID="${MEMBER_ACCOUNT_ID:-575936991244}"
NAME="iameval-deny-delete-in-scpzone"

POLICY_ID=$(aws organizations list-policies --profile "$MGMT_PROFILE" --filter SERVICE_CONTROL_POLICY \
  --query "Policies[?Name=='$NAME'].Id | [0]" --output text)
if [ "$POLICY_ID" = "None" ]; then
  echo "No SCP named $NAME. Nothing to do."
  exit 0
fi

aws organizations detach-policy --profile "$MGMT_PROFILE" --policy-id "$POLICY_ID" --target-id "$MEMBER_ACCOUNT_ID" \
  && echo "Detached $POLICY_ID from $MEMBER_ACCOUNT_ID" || echo "(was not attached)"
aws organizations delete-policy --profile "$MGMT_PROFILE" --policy-id "$POLICY_ID"
echo "Deleted $POLICY_ID"
echo "Left in Organizations: FullAWSAccess, which was there before and stays."
