# iam-policy-eval: how IAM decides, and who a role trusts

A hands-on lab for one of the most common AWS interview topics: **policy evaluation** (explicit deny, SCPs,
resource-based and identity-based policies, permissions boundaries, session policies) and **role trust policies**
(the cross-account mechanics). You predict allow or deny, then the script makes the real AWS call and shows what
happened and which evaluation step decided.

Cost: **$0**. IAM roles and policies are free, and the three S3 buckets stay empty apart from a few tiny test
objects. The SCP is an Organizations policy and is free too.

> Status: run live on 2026-12-08. 26 of 27 scenarios gave the expected result in the recorded run. C1 needs
> the SCP: you ran it yourself while the SCP was attached, then detached it, and that output is not recorded
> in this README. See "Results" below.

## What you will be able to explain afterwards

1. The order AWS evaluates policies in, and why "explicit deny always wins" is only step one.
2. Why an SCP can stop an AdministratorAccess user, and why an SCP can never grant anything.
3. When a resource-based policy is enough on its own, and when it only delegates.
4. What a permissions boundary and a session policy do, and why neither ever grants.
5. What a role needs on both sides: the trust policy on the role and the permission on the caller.
6. How `ExternalId`, `aws:PrincipalOrgID`, `sts:RoleSessionName` and MFA conditions change a trust policy.

## Cheat sheet: the evaluation order

```mermaid
flowchart TD
    req([Request]) --> s1{"1. Explicit Deny in ANY<br/>applicable policy?<br/>(SCP, resource, identity,<br/>boundary, session)"}
    s1 -- yes --> deny([DENY])
    s1 -- no --> s2{"2. Does the account's<br/>SCP chain allow it?<br/>(SCPs never grant, they<br/>only set the ceiling)"}
    s2 -- no --> deny
    s2 -- yes --> s3{"3. Resource-based policy<br/>allows the caller?"}
    s3 -- "names a user ARN or a role<br/>SESSION ARN (same account)" --> allow([ALLOW])
    s3 -- "names a role ARN, the account<br/>root, or nothing matches" --> s4{"4. Identity-based policy<br/>allows it?<br/>(a resource Allow for a role ARN<br/>counts here too, still subject<br/>to steps 5 and 6)"}
    s4 -- "no (implicit deny)" --> deny
    s4 -- yes --> s5{"5. Permissions boundary<br/>(if set) allows it?"}
    s5 -- no --> deny
    s5 -- yes --> s6{"6. Session policy<br/>(if the session has one)<br/>allows it?"}
    s6 -- no --> deny
    s6 -- yes --> allow
```

Reading step 3: an Allow that names a user ARN or a role session ARN is final in the same account. An Allow that
names a **role ARN** is not final: it is still limited by the boundary and session policy (steps 5 and 6). An Allow
that names the **account root** only delegates to identity policies (step 4). The lab's scenarios A4, A5, B3 and B4
test these three cases live.

The same thing as a table, from the caller's point of view:

| Layer | Grants? | Can deny? | Applies to |
|---|---|---|---|
| Explicit `Deny` (anywhere) | no | yes, and it always wins | everything it matches |
| SCP | never | yes (anything not allowed is denied) | every principal in the account, including its root user. Not the management account, not service-linked roles |
| Resource-based policy | yes | yes | the resource |
| Identity-based policy | yes | yes | the user or role |
| Permissions boundary | never | yes (implicit) | one user or role |
| Session policy | never | yes (implicit) | one role session |

Two rules cover most questions:
- **Deny beats allow, wherever each sits.**
- **Ceilings intersect, grants union.** SCP, boundary and session policy are ceilings: the effective permission is
  the intersection. Identity and resource policies grant: in the same account either one is enough.

Source for the order and the same-account and cross-account rules: the AWS IAM User Guide pages
"Policy evaluation logic", "Cross-account policy evaluation logic" and "Permissions boundaries". Where this lab
measured something different from the page, the Results section says so.

## Cheat sheet: trust policies and cross-account roles

A role has two kinds of policy. The **trust policy** says who may assume it. The **permission policies** say what
the session can do afterwards.

| Situation | What `sts:AssumeRole` needs |
|---|---|
| Same account, trust names the caller's ARN | the trust policy alone |
| Same account, trust names the account root | trust policy **and** an `sts:AssumeRole` Allow in the caller's own policy |
| Different account (always) | trust policy in the role's account **and** an `sts:AssumeRole` Allow in the caller's account |

Useful trust-policy conditions:

| Condition | Use |
|---|---|
| `sts:ExternalId` | a third party (SaaS vendor) assumes a role in your account. Stops the confused deputy problem. Not a secret |
| `aws:PrincipalOrgID` | trust "any principal in my organization" without listing account ids |
| `sts:RoleSessionName` | force a naming convention so CloudTrail shows the human behind a shared role |
| `aws:MultiFactorAuthPresent` | require MFA before a human can switch to a sensitive role |
| `sts:SourceIdentity` | a name that follows the person through role chaining |

Facts worth knowing for the interview:
- Role chaining (a role session assumes another role) is capped at **1 hour**, whatever the role's max session
  duration says.
- A trust policy stores a **principal id**, not the ARN. Delete the role it names and create one with the same
  name, and the trust no longer matches. Trust must be edited again.
- A trust policy cannot use a wildcard inside a principal ARN. `Principal: "*"` is only safe with a condition.
- SCPs apply to the **principals** of the account they are attached to, not to its resources. A principal from
  another account reaching a bucket in this account is judged by its own account's SCPs.

## Layout

```
labs/iam-policy-eval/
  stack/     Terraform: 6 evaluation roles, 7 trust-policy roles, 3 buckets, bucket policies, a boundary
  runner/    run.py: predict, then run the real calls (standard library only)
  scp/       the Organizations SCP, plus attach.sh and detach.sh (run from the management account)
```

## Run it

Sign in and apply (from WSL, member account):

```bash
aws sso login --profile aws-playground
export AWS_PROFILE=aws-playground
cd labs/iam-policy-eval/stack
terraform init
terraform apply
sleep 15          # IAM is eventually consistent; give the new policies a moment
cd ../runner
python3 run.py                 # quiz mode: you predict each result first
python3 run.py --no-quiz       # just show results
python3 run.py --only B,D3     # sections and/or single scenarios
```

The scenarios in section C need the SCP. From a shell signed in to the management account:

```bash
bash labs/iam-policy-eval/scp/attach.sh      # creates the SCP and attaches it to the member account
# wait a few minutes, then:
python3 runner/run.py --only C
bash labs/iam-policy-eval/scp/detach.sh      # undo
```

The SCP denies only `s3:DeleteObject` on buckets named `iameval-*-scpzone`, so it cannot lock anything else out.
Run `detach.sh` when you finish. The script does not need any workload resource in the management account.

## Tear down

```bash
bash labs/iam-policy-eval/scp/detach.sh      # from the management account, if you attached the SCP
cd labs/iam-policy-eval/stack
terraform destroy
```

`force_destroy` is on for the buckets, so the test objects do not block the destroy. Local state lives in
`stack/terraform.tfstate` (gitignored). If you lose it, delete by hand: roles and policies named `iameval-*`, and
buckets named `iameval-<account id>-*`.

## Results (live run, 2026-12-08)

| Id | Result | What AWS said decided it |
|---|---|---|
| A1 | DENY | no identity-based policy allows |
| A2 | ALLOW | identity policy |
| A3 | DENY | no identity-based policy allows |
| A4 | ALLOW | bucket policy naming the role ARN, no identity policy |
| A5 | DENY | no identity-based policy allows (a bucket policy naming the account root is not a grant) |
| A6 | DENY | explicit deny in a resource-based policy |
| A7 | DENY | explicit deny in an identity-based policy |
| B1 | ALLOW | identity policy inside the boundary |
| B2 | DENY | no permissions boundary allows |
| B3 | DENY | no permissions boundary allows (bucket policy names the role ARN) |
| B4 | ALLOW | bucket policy names the session ARN: the boundary does not apply |
| B5 | DENY | no session policy allows |
| B6 | DENY | no identity-based policy allows (a session policy cannot add) |
| C1 | ALLOW | the SCP was not attached during this run. You attached it later, ran C1 yourself and detached it; that output is not recorded here. A rerun after the detach returned ALLOW again, as expected |
| C2 | ALLOW | |
| D1 | ALLOW | |
| D2, D4, D5, D8, D9, D11 | DENY | AccessDenied from STS, which does not name the check that failed |
| D3, D6, D7, D10 | ALLOW | |
| D12 | DENY | `ValidationError: The requested DurationSeconds exceeds the 1 hour session limit for roles assumed by role chaining` |

### Where reality differed

**1. The IAM policy simulator is wrong in three cases.** `aws iam simulate-principal-policy` (with the bucket
policy passed as `--resource-policy`) disagreed with the real call:

| Id | Simulator | Real call |
|---|---|---|
| A5 | allowed (matched the bucket policy statement for the account root) | DENY |
| B3 | allowed, even while reporting "boundary allows: False" | DENY |
| B4 | implicitDeny | ALLOW |

These are exactly the resource-policy edge cases: account root as principal, and a boundary against a grant to
a role ARN versus a session ARN. Lesson: use the simulator for identity policies. For resource-policy edge cases,
test with a real call. Also, the simulator cannot model session policies at all (B5, B6).

**2. The error message is the best debugging tool.** For S3 the real AccessDenied names the layer that decided:
`because no identity-based policy allows`, `because no permissions boundary allows`, `because no session policy
allows`, `with an explicit deny in a resource-based policy`, and so on. STS does not: an AssumeRole denial only
gives an authorization id, which can be looked up in the console or with the `GetRequestAuthorizationDetails` API.

**3. Your SSO session is itself a role session.** D12 shows the chaining limit from a lab role. The same
happens from an IAM Identity Center session: asking `iameval-t-root` (max session 2 hours) for 7200 seconds
from the SSO administrator session failed with the same `exceeds the 1 hour session limit for roles assumed
by role chaining` error (checked by hand on 2026-12-08; not one of the runner's scenarios).

**4. A member account cannot see its own SCPs.** From the member account, `aws organizations
list-policies-for-target` failed with `AccessDeniedException`, and the attach and detach events are not in the
member account's CloudTrail. Only the management account (or a delegated administrator) can answer "which SCPs
apply here?". When an AccessDenied names "a service control policy", that question goes to whoever runs the
organization.

## What this lab cannot show

- **A real second account.** The trust and resource-policy mechanics are shown with roles in one account. The
  two-sided cross-account rule is in the cheat sheet above, but it is not executed here.
- **Allow-list SCPs.** Removing `FullAWSAccess` from the account would risk locking out the SSO administrator.
  The lab uses a deny-list SCP, the common pattern. The "an SCP must also allow it" step is explained, not run.
- **MFA.** D11 shows the refusal for a session without MFA. Passing needs a user with an MFA device.

## Questions to practise answering aloud

1. A user has `AdministratorAccess` and still gets AccessDenied on S3. List every place the cause could be.
2. What is the difference between an SCP and a permissions boundary?
3. A bucket policy allows the account root. Can every role in the account read the bucket? Why or why not?
4. Same account: a bucket policy names role X. X has no identity policy. Allowed? What changes if the bucket is in
   another account?
5. Why does a trust policy that names `arn:aws:iam::123456789012:root` still need something on the caller side?
6. A SaaS vendor wants to assume a role in your account. What goes in the trust policy and why?
7. What is the confused deputy problem, and does `ExternalId` prove who the caller is?
8. How do you let every account in your organization read a central bucket without listing the account ids?
9. You attach a permissions boundary to a role. Does it give the role any new permissions?
10. A session policy allows `s3:*`. The role's identity policy allows only `s3:GetObject`. What can the session do?
11. Why is `Principal: "*"` in a trust policy sometimes fine and usually dangerous?
12. Role A assumes role B, then asks for a 4 hour session. What happens?
