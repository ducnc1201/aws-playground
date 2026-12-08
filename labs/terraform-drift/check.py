#!/usr/bin/env python3
"""Grade an exercise against the real AWS account and the Terraform state in work/.

    python3 check.py 1      after exercise 1 (import)
    python3 check.py 2      after exercise 2 (drift)
    python3 check.py 3      after exercise 3 (refactor without replacement)

Standard library only. Needs the AWS CLI, terraform, and an SSO session for the member account.
"""

import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.join(HERE, "work")
PROFILE = os.environ.get("AWS_PROFILE", "aws-playground")
REGION = os.environ.get("AWS_DEFAULT_REGION", "us-east-1")

GREEN, RED, DIM, RESET = ("\033[32m", "\033[31m", "\033[2m", "\033[0m") if sys.stdout.isatty() else ("", "", "", "")
results = []


def check(ok, what, hint=""):
    results.append(ok)
    print(f"  {GREEN + 'PASS' if ok else RED + 'FAIL'}{RESET}  {what}" + (f"\n        {DIM}{hint}{RESET}" if hint and not ok else ""))


def tf(*args):
    return subprocess.run(["terraform", f"-chdir={WORK}", *args], capture_output=True, text=True)


def aws(*args):
    env = dict(os.environ, AWS_PROFILE=PROFILE, AWS_PAGER="")
    p = subprocess.run(["aws", *args, "--region", REGION, "--output", "json"], capture_output=True, text=True, env=env)
    if p.returncode != 0:
        return None
    return json.loads(p.stdout) if p.stdout.strip() else {}


def ids():
    with open(os.path.join(WORK, "ids.auto.tfvars.json")) as f:
        return json.load(f)["ids"]


def state():
    """address -> attribute values, for every managed resource in the state (root and modules)."""
    p = tf("show", "-json")
    if p.returncode != 0 or not p.stdout.strip():
        return {}
    data = json.loads(p.stdout).get("values") or {}
    out = {}

    def walk(mod):
        for r in mod.get("resources", []):
            if r.get("mode") == "managed":
                out[r["address"]] = r.get("values", {})
        for child in mod.get("child_modules", []):
            walk(child)

    walk(data.get("root_module") or {})
    return out


def plan_is_clean():
    p = tf("plan", "-detailed-exitcode", "-input=false", "-lock=false", "-no-color")
    if p.returncode == 0:
        check(True, "terraform plan: no changes (code, state and AWS agree)")
        return
    if p.returncode == 2:
        lines = [ln.strip() for ln in p.stdout.splitlines()
                 if ln.strip().startswith("#") or ln.startswith("Plan:")]
        check(False, "terraform plan: no changes", "plan wants to do this:\n        " + "\n        ".join(lines[:15]))
    else:
        err = (p.stderr or p.stdout).strip().splitlines()
        check(False, "terraform plan runs", " | ".join(err[-4:]))


EX1_ADDRESSES = [
    "aws_vpc.this", "aws_subnet.a", "aws_subnet.b", "aws_internet_gateway.this", "aws_route_table.public",
    "aws_route_table_association.a", "aws_route_table_association.b", "aws_security_group.app",
    "aws_s3_bucket.artifacts", "aws_s3_bucket_versioning.artifacts", "aws_s3_bucket_public_access_block.artifacts",
    "aws_iam_role.app", "aws_iam_role_policy.app_read",
]


def ex1():
    print("Exercise 1: everything imported, nothing created or replaced")
    st, i = state(), ids()
    for a in EX1_ADDRESSES:
        check(a in st, f"{a} is in the state", "add an import block for it and run terraform apply")
    if "aws_vpc.this" in st:
        check(st["aws_vpc.this"].get("id") == i["vpc"], "the VPC in state is the hand-made one (same id)")
    if "aws_security_group.app" in st:
        check(st["aws_security_group.app"].get("id") == i["sg"], "the security group in state is the hand-made one")
    plan_is_clean()


def ex2():
    print("Exercise 2: drift reconciled, each change reverted or accepted as the README's story says")
    i = ids()
    rules = (aws("ec2", "describe-security-group-rules", "--filters", f"Name=group-id,Values={i['sg']}") or {}).get("SecurityGroupRules", [])
    check(not any(not r["IsEgress"] and r.get("FromPort") == 22 for r in rules),
          "1. SSH from the world is gone (reverted)", "terraform apply removes it if the code does not have it")
    sg = ((aws("ec2", "describe-security-groups", "--group-ids", i["sg"]) or {}).get("SecurityGroups") or [{}])[0]
    owner = {t["Key"]: t["Value"] for t in sg.get("Tags", [])}.get("owner")
    check(owner == "platform-team", "2. security group owner tag is platform-team (accepted into code)",
          f"owner is {owner!r}; put the new value in the code instead of letting apply revert it")
    ver = (aws("s3api", "get-bucket-versioning", "--bucket", i["bucket"]) or {}).get("Status")
    check(ver == "Enabled", "3. bucket versioning is Enabled again (reverted)", f"status is {ver!r}")
    rts = ((aws("ec2", "describe-route-tables", "--route-table-ids", i["rtb"]) or {}).get("RouteTables") or [{}])[0]
    check(any(r.get("DestinationCidrBlock") == "0.0.0.0/0" and r.get("GatewayId") == i["igw"] for r in rts.get("Routes", [])),
          "4. default route to the internet gateway is back (reverted)")
    pol = (aws("iam", "get-role-policy", "--role-name", i["role"], "--policy-name", "read-artifacts") or {}).get("PolicyDocument", {})
    actions = [a for s in pol.get("Statement", []) for a in ([s["Action"]] if isinstance(s.get("Action"), str) else s.get("Action", []))]
    check("s3:PutObject" in actions, "5. role can still write artifacts (accepted into code)",
          "the change was approved: add s3:PutObject to the policy in the code")
    rogue = (aws("ec2", "describe-subnets", "--filters", "Name=tag:Name,Values=tfdrift-rogue") or {}).get("Subnets", [])
    check(not rogue, "6. the unexplained subnet is gone",
          "terraform plan never shows it (it is not in the state). Find it and delete it.")
    plan_is_clean()


EX3_ADDRESSES = [
    "module.network.aws_vpc.main", 'module.network.aws_subnet.public["a"]', 'module.network.aws_subnet.public["b"]',
    "module.network.aws_internet_gateway.main", "module.network.aws_route_table.public",
    'module.network.aws_route_table_association.public["a"]', 'module.network.aws_route_table_association.public["b"]',
    "aws_security_group.app", "aws_vpc_security_group_ingress_rule.https", "aws_vpc_security_group_ingress_rule.postgres",
    "aws_vpc_security_group_egress_rule.all",
]


def ex3():
    print("Exercise 3: refactored without replacing anything")
    st, i = state(), ids()
    for a in EX3_ADDRESSES:
        check(a in st, f"{a} is in the state")
    for old in ["aws_vpc.this", "aws_subnet.a", "aws_subnet.b", "aws_internet_gateway.this"]:
        check(old not in st, f"old address {old} is gone from the state")
    same = [
        ("module.network.aws_vpc.main", "vpc"), ('module.network.aws_subnet.public["a"]', "subnet_a"),
        ('module.network.aws_subnet.public["b"]', "subnet_b"), ("module.network.aws_internet_gateway.main", "igw"),
        ("module.network.aws_route_table.public", "rtb"), ("aws_security_group.app", "sg"),
        ("aws_vpc_security_group_ingress_rule.https", "sgr_https"),
        ("aws_vpc_security_group_ingress_rule.postgres", "sgr_postgres"),
        ("aws_vpc_security_group_egress_rule.all", "sgr_egress"),
    ]
    for addr, key in same:
        if addr in st:
            check(st[addr].get("id") == i[key], f"{addr} still has its original id ({i[key]})",
                  "a different id means it was destroyed and recreated: that is the outage the moved block prevents")
    check("aws_iam_role.app" not in st and "aws_iam_role_policy.app_read" not in st,
          "IAM role and policy are no longer in the state")
    check(aws("iam", "get-role", "--role-name", i["role"]) is not None, "the IAM role still exists in AWS (not destroyed)")
    plan_is_clean()


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("1", "2", "3"):
        sys.exit(__doc__)
    if not os.path.exists(os.path.join(WORK, "ids.auto.tfvars.json")):
        sys.exit("work/ids.auto.tfvars.json is missing. Run clickops/create.sh first.")
    if aws("sts", "get-caller-identity") is None:
        sys.exit(f"No AWS session. Run: aws sso login --profile {PROFILE}")
    {"1": ex1, "2": ex2, "3": ex3}[sys.argv[1]]()
    print(f"\n{sum(results)}/{len(results)} checks passed" + (" - done!" if all(results) else ""))
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
