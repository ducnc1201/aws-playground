#!/usr/bin/env python3
"""Delete everything this lab can create, whether Terraform manages it or not.

Use it after `terraform destroy` (exercise 3 leaves the IAM role behind on purpose), or instead of it if the
state is gone. It only touches: VPCs tagged lab=tf-drift and what is inside them, the bucket
tfdrift-<account>-artifacts, and the IAM role tfdrift-app-role.

    python3 clickops/cleanup.py
"""

import json
import os
import subprocess
import sys

PROFILE = os.environ.get("AWS_PROFILE", "aws-playground")
REGION = os.environ.get("AWS_DEFAULT_REGION", "us-east-1")
EXPECTED_ACCOUNT = os.environ.get("EXPECTED_ACCOUNT", "575936991244")
ROLE = "tfdrift-app-role"


def aws(*args, check=True):
    env = dict(os.environ, AWS_PROFILE=PROFILE, AWS_PAGER="")
    p = subprocess.run(["aws", *args, "--region", REGION, "--output", "json"], capture_output=True, text=True, env=env)
    if p.returncode != 0:
        if check:
            raise RuntimeError(f"aws {' '.join(args[:2])}: {p.stderr.strip()}")
        return None
    return json.loads(p.stdout) if p.stdout.strip() else {}


def say(msg):
    print("  " + msg)


def clean_bucket(acct):
    bucket = f"tfdrift-{acct}-artifacts"
    if aws("s3api", "head-bucket", "--bucket", bucket, check=False) is None:
        return
    print(f"Bucket {bucket}")
    while True:  # every version and delete marker, so a versioned bucket can be deleted
        page = aws("s3api", "list-object-versions", "--bucket", bucket, "--max-items", "1000")
        objs = [{"Key": o["Key"], "VersionId": o["VersionId"]}
                for o in (page.get("Versions") or []) + (page.get("DeleteMarkers") or [])]
        if not objs:
            break
        aws("s3api", "delete-objects", "--bucket", bucket, "--delete", json.dumps({"Objects": objs, "Quiet": True}))
        say(f"deleted {len(objs)} object versions")
    aws("s3api", "delete-bucket", "--bucket", bucket)
    say("deleted")


def clean_role():
    if aws("iam", "get-role", "--role-name", ROLE, check=False) is None:
        return
    print(f"IAM role {ROLE}")
    for name in aws("iam", "list-role-policies", "--role-name", ROLE)["PolicyNames"]:
        aws("iam", "delete-role-policy", "--role-name", ROLE, "--policy-name", name)
        say(f"deleted inline policy {name}")
    for p in aws("iam", "list-attached-role-policies", "--role-name", ROLE)["AttachedPolicies"]:
        aws("iam", "detach-role-policy", "--role-name", ROLE, "--policy-arn", p["PolicyArn"])
    aws("iam", "delete-role", "--role-name", ROLE)
    say("deleted")


def clean_vpcs():
    vpcs = aws("ec2", "describe-vpcs", "--filters", "Name=tag:lab,Values=tf-drift")["Vpcs"]
    for v in vpcs:
        vpc = v["VpcId"]
        print(f"VPC {vpc}")
        flt = f"Name=vpc-id,Values={vpc}"
        for sg in aws("ec2", "describe-security-groups", "--filters", flt)["SecurityGroups"]:
            if sg["GroupName"] != "default":
                aws("ec2", "delete-security-group", "--group-id", sg["GroupId"])
                say(f"deleted security group {sg['GroupId']}")
        for igw in aws("ec2", "describe-internet-gateways", "--filters", f"Name=attachment.vpc-id,Values={vpc}")["InternetGateways"]:
            aws("ec2", "detach-internet-gateway", "--internet-gateway-id", igw["InternetGatewayId"], "--vpc-id", vpc)
            aws("ec2", "delete-internet-gateway", "--internet-gateway-id", igw["InternetGatewayId"])
            say(f"deleted internet gateway {igw['InternetGatewayId']}")
        for rt in aws("ec2", "describe-route-tables", "--filters", flt)["RouteTables"]:
            main = any(a.get("Main") for a in rt.get("Associations", []))
            for a in rt.get("Associations", []):
                if not a.get("Main"):
                    aws("ec2", "disassociate-route-table", "--association-id", a["RouteTableAssociationId"])
            if not main:
                aws("ec2", "delete-route-table", "--route-table-id", rt["RouteTableId"])
                say(f"deleted route table {rt['RouteTableId']}")
        for sn in aws("ec2", "describe-subnets", "--filters", flt)["Subnets"]:
            aws("ec2", "delete-subnet", "--subnet-id", sn["SubnetId"])
            say(f"deleted subnet {sn['SubnetId']}")
        aws("ec2", "delete-vpc", "--vpc-id", vpc)
        say("deleted")


def main():
    acct = aws("sts", "get-caller-identity")["Account"]
    if acct != EXPECTED_ACCOUNT:
        sys.exit(f"Signed in to {acct}, expected {EXPECTED_ACCOUNT}. Stopping.")
    clean_bucket(acct)
    clean_role()
    clean_vpcs()
    print("Nothing from the lab is left (bucket, role, tagged VPCs).")


if __name__ == "__main__":
    main()
