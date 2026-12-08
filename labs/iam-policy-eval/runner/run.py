#!/usr/bin/env python3
"""Predict, then run: real AWS calls that show how IAM decides.

For each scenario the script shows who calls what, asks you to predict allow or deny, makes the REAL call
(as the role, with real STS credentials), and then explains the result. For S3 scenarios it also asks the
IAM policy simulator, which reports which evaluation step decided.

Needs: the stack applied (../stack), the AWS CLI on PATH and an SSO session for the member account.
Standard library only, no pip install.

    python3 run.py                  quiz mode (asks you to predict first)
    python3 run.py --no-quiz        just run everything and print results
    python3 run.py --only A,D3      sections (A, B, C, D) and/or single ids
    python3 run.py --list           list the scenarios
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
STACK = os.path.join(HERE, "..", "stack")
PROFILE = os.environ.get("AWS_PROFILE", "aws-playground")

BOLD, DIM, RED, GREEN, YELLOW, RESET = "\033[1m", "\033[2m", "\033[31m", "\033[32m", "\033[33m", "\033[0m"
if not sys.stdout.isatty() or os.environ.get("NO_COLOR"):
    BOLD = DIM = RED = GREEN = YELLOW = RESET = ""

# ---------------------------------------------------------------------------------------------------
# Scenarios. "who" is "admin" (your SSO session) or an eval role name from the stack. Fields:
#   call   s3 get/put/delete on a bucket key, or assume a role (trust scenarios)
#   expect allow | deny (what the lab author predicts; the run shows what AWS really does)
#   why    the rule to remember
# ---------------------------------------------------------------------------------------------------

S = []


def add(sid, title, who, call, expect, why, note=None, session_policy=None, prep=None, chain=None):
    S.append(dict(id=sid, title=title, who=who, call=call, expect=expect, why=why, note=note,
                  session_policy=session_policy, prep=prep, chain=chain))


def s3(verb, bucket, key="hello.txt"):
    return dict(kind="s3", verb=verb, bucket=bucket, key=key)


def assume(target, **kw):
    return dict(kind="assume", target=target, **kw)


# --- A. How the pieces combine (S3) -----------------------------------------------------------------
add("A1", "No policy anywhere: the default is deny", "nothing", s3("get", "locked"), "deny",
    "Everything starts as an implicit deny. A request needs an explicit Allow somewhere.",
    note="The role has no policies and the locked bucket policy does not mention it.")
add("A2", "An identity policy Allow is enough in the same account", "reader", s3("get", "main"), "allow",
    "Same account: an Allow in the identity policy OR the resource policy is enough (a union).",
    note="Identity policy: s3:GetObject on main and locked. The main bucket policy does not mention this role.")
add("A3", "Allow covers only what it lists", "reader", s3("put", "main", "a3.txt"), "deny",
    "No statement allows s3:PutObject, so it is an implicit deny.")
add("A4", "A resource policy alone can grant (same account, role ARN)", "resource_only", s3("get", "main"), "allow",
    "Same account: a resource policy that names the role ARN grants access with no identity policy at all.",
    note="The role has no policies. The main bucket policy Allows this exact role ARN.")
add("A5", "Naming the account root in a resource policy is NOT a grant to its roles", "nothing", s3("get", "main"), "deny",
    "A resource policy that names the account root only delegates: the caller's identity policy must still allow it.",
    note="The main bucket policy Allows the account root for GetObject. The role has no identity policy.")
add("A6", "Explicit Deny in a RESOURCE policy beats an identity Allow", "reader", s3("get", "locked"), "deny",
    "An explicit Deny anywhere wins over any Allow anywhere.",
    note="Identity policy allows GetObject on locked. The locked bucket policy explicitly Denies this role.")
add("A7", "Explicit Deny in an IDENTITY policy beats a resource Allow", "identity_deny", s3("get", "main"), "deny",
    "Same rule from the other side: deny always wins, whichever policy it sits in.",
    note="Identity policy: Allow s3:* but Deny s3:GetObject. The main bucket policy Allows this role as well.")

# --- B. Boundaries and session policies ---------------------------------------------------------------
add("B1", "Inside the boundary: allowed", "bounded", s3("get", "main"), "allow",
    "Identity policy AND permissions boundary must both allow. Here both do.",
    note="Identity: s3:* on main. Boundary: s3:GetObject only.")
add("B2", "Outside the boundary: denied, even though the identity policy allows it", "bounded", s3("put", "main", "b2.txt"), "deny",
    "A boundary never grants. It is a ceiling: the effective permission is the intersection.",
    note="Identity: s3:* on main. Boundary: s3:GetObject only, so PutObject is an implicit deny.")
add("B3", "A resource policy naming the ROLE ARN is still limited by the boundary", "bounded_resource",
    s3("put", "main", "by-role-arn/b3.txt"), "deny",
    "Documented rule: for a role ARN principal the boundary and session policy still apply.",
    note="No identity policy. The bucket policy Allows PutObject for this role ARN. Boundary: GetObject only.")
add("B4", "A resource policy naming the SESSION ARN is not limited by the boundary", "bounded_resource",
    s3("put", "main", "by-session-arn/b4.txt"), "allow",
    "Documented rule: a grant to the assumed-role session ARN is not limited by boundary or session policy.",
    note="Same role and boundary as B3, but the bucket policy names arn:aws:sts::...:assumed-role/<role>/iameval-run.")
add("B5", "A session policy can only shrink: reading is cut", "reader", s3("get", "main"), "deny",
    "Session policy = a further ceiling passed at AssumeRole time. Effective = identity AND session policy.",
    note="Identity allows GetObject, but the session was created with a session policy that allows only ListBucket.",
    session_policy={"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": "s3:ListBucket", "Resource": "*"}]})
add("B6", "A session policy can never add permissions", "reader", s3("put", "main", "b6.txt"), "deny",
    "A session policy that allows PutObject does not help: the identity policy does not allow it.",
    note="The session policy allows s3:*, but the role's identity policy has no PutObject.",
    session_policy={"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": "s3:*", "Resource": "*"}]})

# --- C. Service control policy (needs scp/attach.sh run from the management account) --------------------
add("C1", "An SCP deny beats AdministratorAccess", "admin", s3("delete", "scpzone", "c1.txt"), "deny",
    "SCPs never grant. They set the maximum for every principal in the account, including its administrators.",
    note="You are AdministratorAccess. The SCP denies s3:DeleteObject on iameval-*-scpzone. If this says ALLOW, "
         "the SCP is not attached yet (see scp/).",
    prep=[("scpzone", "c1.txt")])
add("C2", "Same admin, same action, another bucket: allowed", "admin", s3("delete", "main", "c2.txt"), "allow",
    "The SCP only matches the scpzone bucket. Everything else still works.",
    prep=[("main", "c2.txt")])

# --- D. Role trust policies (cross-account mechanics, shown inside one account) ----------------------------
add("D1", "Trust names the account root, caller's identity policy allows sts:AssumeRole", "admin",
    assume("root"), "allow",
    "Trust policy (on the role) AND the caller's sts:AssumeRole permission. Root in trust = 'delegate to the account'.")
add("D2", "Trust names a different principal: even an administrator is refused", "admin",
    assume("only_nothing"), "deny",
    "The trust policy is the gate. No Allow in the caller's identity policy can replace it.",
    note="iameval-t-only-nothing trusts exactly one role, and it is not yours.")
add("D3", "Trust names the caller's ARN: no identity policy needed (same account)", "nothing",
    assume("only_nothing"), "allow",
    "Same account: a trust policy naming the principal ARN is enough by itself. Cross-account it would NOT be.",
    note="The caller role has no policies at all, not even sts:AssumeRole.")
add("D4", "Trust names the account root: the caller needs sts:AssumeRole in its own policy", "nothing",
    assume("root"), "deny",
    "Root in a trust policy delegates to the trusted account's IAM. The caller has no sts:AssumeRole Allow.")
add("D5", "ExternalId required but not given", "admin", assume("external"), "deny",
    "Condition sts:ExternalId in the trust policy. This is the confused-deputy defence for third parties.")
add("D6", "ExternalId given", "admin", assume("external", external_id=True), "allow",
    "The ExternalId is not a secret and not authentication. It proves the caller is acting for the right customer.")
add("D7", "Trust uses aws:PrincipalOrgID with Principal *: your org matches", "admin", assume("org"), "allow",
    "'Anyone in my organization' without listing account ids. The condition is what makes Principal * safe.")
add("D8", "Same shape, a different organization id", "admin", assume("org_wrong"), "deny",
    "The condition decides. Principal * with no condition would be open to every AWS account.")
add("D9", "Session name must match alice-*: wrong name", "admin", assume("session_name", session_name="bob-laptop"), "deny",
    "sts:RoleSessionName lets a trust policy enforce a naming convention, so CloudTrail shows who used a shared role.")
add("D10", "Session name must match alice-*: right name", "admin", assume("session_name", session_name="alice-laptop"), "allow",
    "Same call, only the session name differs.")
add("D11", "Trust requires MFA: an SSO session has none", "admin", assume("mfa"), "deny",
    "aws:MultiFactorAuthPresent is true only when the caller signed in with MFA. Cross-account roles for humans usually require it.")
add("D12", "Role chaining: asking for 2 hours fails even though the role allows 2 hours", "nothing",
    assume("only_nothing", duration=7200), "deny",
    "Assuming a role from a role session caps the new session at 1 hour, whatever max session duration the role has.",
    note="D3 shows the same call works with the default 1 hour.")

# ---------------------------------------------------------------------------------------------------
# Plumbing
# ---------------------------------------------------------------------------------------------------


def load_lab():
    out = subprocess.run(["terraform", f"-chdir={STACK}", "output", "-json", "lab"], capture_output=True, text=True)
    if out.returncode != 0 or not out.stdout.strip():
        sys.exit("Cannot read the stack outputs. Run `terraform apply` in labs/iam-policy-eval/stack first.\n" + out.stderr)
    return json.loads(out.stdout)


def aws(args, creds=None, stdin=None):
    env = dict(os.environ)
    if creds:
        env.pop("AWS_PROFILE", None)
        env.update(AWS_ACCESS_KEY_ID=creds["AccessKeyId"], AWS_SECRET_ACCESS_KEY=creds["SecretAccessKey"],
                   AWS_SESSION_TOKEN=creds["SessionToken"])
    else:
        env["AWS_PROFILE"] = PROFILE
    env["AWS_PAGER"] = ""
    p = subprocess.run(["aws", *args, "--region", LAB["region"], "--output", "json"], capture_output=True, text=True,
                       env=env, input=stdin)
    return p.returncode, p.stdout, p.stderr.strip()


def assume_role(role_arn, creds=None, session_name=None, session_policy=None, duration=None, external_id=None):
    args = ["sts", "assume-role", "--role-arn", role_arn, "--role-session-name", session_name or LAB["session_name"]]
    if session_policy:
        args += ["--policy", json.dumps(session_policy)]
    if duration:
        args += ["--duration-seconds", str(duration)]
    if external_id:
        args += ["--external-id", external_id]
    rc, out, err = aws(args, creds)
    return rc, (json.loads(out)["Credentials"] if rc == 0 else err)


def classify(rc, err):
    if rc == 0:
        return "allow"
    if re.search(r"AccessDenied|Access Denied|not authorized|is not authorized|explicit deny|ValidationError.*[Dd]uration", err):
        return "deny"
    return "error"


def short_err(err):
    """The useful part of an AWS error. S3 (and most services) name the layer that decided; STS does not."""
    lines = [ln for ln in err.splitlines() if ln.strip()]
    msg = next((ln for ln in lines if "error occurred" in ln), lines[-1] if lines else "")
    reason = re.search(r"(because no [\w\- ]+? allows the [\w:]+ action|with an explicit deny in an? [\w\- ]+? policy)", msg)
    if reason:
        return "decided by: " + reason.group(1)
    if "AssumeRole" in msg and "AccessDenied" in msg:
        return ("AccessDenied (STS does not say which check failed. The message carries an authorization id "
                "you can look up in the console or with the GetRequestAuthorizationDetails API)")
    msg = re.sub(r"^.*?An error occurred \(", "", msg)
    return re.sub(r"\) when calling the \w+ operation", ":", msg, count=1)


def run_scenario(sc):
    """Returns (outcome, detail). outcome is allow / deny / error."""
    creds = None
    # Who is calling
    if sc["who"] != "admin":
        role_arn = LAB["eval_roles"][sc["who"]]
        rc, res = assume_role(role_arn, session_policy=sc["session_policy"])
        if rc != 0:
            return "error", "could not assume the caller role: " + res
        creds = res
    call = sc["call"]
    if call["kind"] == "assume":
        kw = {}
        if call.get("external_id"):
            kw["external_id"] = LAB["external_id"]
        if call.get("session_name"):
            kw["session_name"] = call["session_name"]
        if call.get("duration"):
            kw["duration"] = call["duration"]
        rc, res = assume_role(LAB["trust_roles"][call["target"]], creds=creds, **kw)
        return classify(rc, res if rc else ""), ("" if rc == 0 else short_err(res))
    bucket, key = LAB["buckets"][call["bucket"]], call["key"]
    if call["verb"] == "get":
        rc, _, err = aws(["s3api", "get-object", "--bucket", bucket, "--key", key, os.devnull], creds)
    elif call["verb"] == "put":
        with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
            f.write("lab\n")
            f.flush()
            rc, _, err = aws(["s3api", "put-object", "--bucket", bucket, "--key", key, "--body", f.name], creds)
    else:
        rc, _, err = aws(["s3api", "delete-object", "--bucket", bucket, "--key", key], creds)
    return classify(rc, err), ("" if rc == 0 else short_err(err))


def simulate(sc):
    """Ask the IAM policy simulator which evaluation step decides. S3 calls made by a role only."""
    call = sc["call"]
    if call["kind"] != "s3" or sc["who"] == "admin":
        return None
    if sc["session_policy"]:
        return "not asked: the simulator cannot model a session policy"
    bucket = LAB["buckets"][call["bucket"]]
    action = {"get": "s3:GetObject", "put": "s3:PutObject", "delete": "s3:DeleteObject"}[call["verb"]]
    args = ["iam", "simulate-principal-policy", "--policy-source-arn", LAB["eval_roles"][sc["who"]],
            "--action-names", action, "--resource-arns", f"arn:aws:s3:::{bucket}/{call['key']}"]
    rc, pol, _ = aws(["s3api", "get-bucket-policy", "--bucket", bucket, "--query", "Policy", "--output", "text"])
    if rc == 0 and pol.strip():
        args += ["--resource-policy", json.loads(pol) if pol.strip().startswith('"') else pol.strip()]
    rc, out, err = aws(args)
    if rc != 0:
        return "simulator error: " + short_err(err)
    r = json.loads(out)["EvaluationResults"][0]
    bits = [r["EvalDecision"]]
    pb = r.get("PermissionsBoundaryDecisionDetail")
    if pb is not None:
        bits.append(f"boundary allows: {pb['AllowedByPermissionsBoundary']}")
    if r.get("MatchedStatements"):
        bits.append("matched: " + ", ".join(sorted({m.get("SourcePolicyId", "?") for m in r["MatchedStatements"]})))
    return "; ".join(bits)


def prepare(sc):
    """Create the objects a delete scenario needs, as admin."""
    for bucket, key in sc["prep"] or []:
        with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
            f.write("to delete\n")
            f.flush()
            aws(["s3api", "put-object", "--bucket", LAB["buckets"][bucket], "--key", key, "--body", f.name])


def describe_call(sc):
    c = sc["call"]
    who = "you (AdministratorAccess via SSO)" if sc["who"] == "admin" else f"role iameval-{sc['who'].replace('_', '-')}"
    if c["kind"] == "assume":
        extra = ""
        if c.get("external_id"):
            extra += " with ExternalId"
        if c.get("session_name"):
            extra += f" with session name {c['session_name']}"
        if c.get("duration"):
            extra += f" asking for {c['duration']} seconds"
        return who, f"sts:AssumeRole on iameval-t-{c['target'].replace('_', '-')}{extra}"
    verb = {"get": "s3:GetObject", "put": "s3:PutObject", "delete": "s3:DeleteObject"}[c["verb"]]
    return who, f"{verb} on the {c['bucket']} bucket, key {c['key']}"


def select(only):
    if not only:
        return S
    want = [w.strip().upper() for w in only.split(",") if w.strip()]
    return [s for s in S if s["id"] in want or s["id"][0] in want]


def main():
    global LAB
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--no-quiz", action="store_true", help="do not ask for predictions")
    ap.add_argument("--no-simulate", action="store_true", help="skip the policy simulator lookups")
    ap.add_argument("--only", help="comma list of sections (A,B,C,D) and/or ids (A5,D3)")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()

    chosen = select(a.only)
    if a.list:
        for sc in chosen:
            print(f"{sc['id']:4} {sc['title']}")
        return
    LAB = load_lab()
    quiz = not a.no_quiz and sys.stdin.isatty()
    rc, out, err = aws(["sts", "get-caller-identity"])
    if rc != 0:
        sys.exit("No AWS session. Run: aws sso login --profile " + PROFILE + "\n" + err)
    if json.loads(out)["Account"] != LAB["account_id"]:
        sys.exit("Signed in to the wrong account.")

    right = total = 0
    surprises = []
    for sc in chosen:
        print(f"\n{BOLD}{sc['id']}  {sc['title']}{RESET}")
        who, req = describe_call(sc)
        print(f"  Caller : {who}")
        print(f"  Request: {req}")
        if sc["note"]:
            print(f"  Setup  : {sc['note']}")
        guess = None
        if quiz:
            while guess not in ("a", "d", "s"):
                guess = input("  Your prediction, [a]llow / [d]eny / [s]kip: ").strip().lower()[:1]
        prepare(sc)
        outcome, detail = run_scenario(sc)
        colour = GREEN if outcome == "allow" else RED if outcome == "deny" else YELLOW
        print(f"  Result : {colour}{outcome.upper()}{RESET}" + (f"  {DIM}{detail}{RESET}" if detail else ""))
        if not a.no_simulate:
            sim = simulate(sc)
            if sim:
                sim_says = "allow" if sim.startswith("allowed") else "deny" if "Deny" in sim.split(";")[0] else None
                warn = f"  {YELLOW}<- the simulator disagrees with the real call{RESET}" if sim_says and sim_says != outcome else ""
                print(f"  Simulator: {sim}{warn}")
        if guess in ("a", "d"):
            total += 1
            ok = {"a": "allow", "d": "deny"}[guess] == outcome
            right += ok
            print("  " + (f"{GREEN}Correct.{RESET}" if ok else f"{RED}Not quite.{RESET}"))
        print(f"  Rule   : {sc['why']}")
        if outcome != sc["expect"]:
            surprises.append((sc["id"], sc["expect"], outcome))
            print(f"  {YELLOW}Note: the lab expected {sc['expect'].upper()} here. See the README section 'Where reality differed'.{RESET}")
    if total:
        print(f"\n{BOLD}Score: {right}/{total}{RESET}")
    if surprises:
        print(f"{YELLOW}Results that differ from the lab's expectation: {surprises}{RESET}")


LAB = {}

if __name__ == "__main__":
    main()
