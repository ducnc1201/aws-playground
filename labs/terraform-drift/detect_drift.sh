#!/usr/bin/env bash
# Exercise 4: drift detection the way a scheduled CI job does it. Exit codes:
#   0  no drift          1  error          2  drift found (fail the job, alert someone)
#
# -refresh-only asks only "does AWS still match the state?", without comparing to the code. A normal
# `plan -detailed-exitcode` would also report code changes that are merged but not yet applied.
#
# Why not simply `terraform plan -refresh-only -detailed-exitcode`? In this lab (Terraform 1.17.3) it exited 2
# even when there was no drift at all: a refresh-only plan counts as "has changes". So the script saves the
# plan and counts the entries in `resource_drift` of its JSON form instead.
#
#   bash detect_drift.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/work" || exit 1

if ! terraform plan -refresh-only -input=false -lock=false -no-color -out=drift.tfplan > drift.txt 2>&1; then
  echo "Drift check failed:"; tail -20 drift.txt; exit 1
fi

terraform show -json drift.tfplan | python3 -c '
import json, sys
drift = json.load(sys.stdin).get("resource_drift", [])
for r in drift:
    print("  " + r["address"] + ": " + "/".join(r["change"]["actions"]))
sys.exit(2 if drift else 0)
'
rc=$?
rm -f drift.tfplan
case $rc in
  0) echo "No drift." ;;
  2) echo "DRIFT FOUND in the resources above (details: work/drift.txt)." ;;
  *) echo "Could not read the plan (exit $rc)." ; rc=1 ;;
esac
exit $rc
