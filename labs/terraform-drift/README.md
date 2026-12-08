# terraform-drift: bring click-ops under Terraform, reconcile drift, refactor without replacing

Real infrastructure is rarely born in Terraform. Someone builds it in the console, someone "quickly" changes a
security group during an incident, and one day you are asked to put it all under code without an outage. This
lab is that job in miniature:

1. **Import** hand-made resources into Terraform until `plan` says *no changes*.
2. **Reconcile drift**: six out-of-band changes, each with a story that says whether to revert or accept it.
3. **Refactor** (rename, `for_each`, a module, split security group rules, hand a role to another team) with
   **zero replacements**.
4. **Detect drift** the way a scheduled CI job does.
5. Optional drills: lost state, migrating state to S3.

A checker (`check.py`) grades each exercise against the real account and the state.

Cost: **$0**. A VPC, subnets, an internet gateway, route tables, a security group, an empty S3 bucket and an
IAM role are all free. There is no NAT gateway and no instance.

> Status: run live on 2026-12-08 with Terraform 1.17.3 and AWS provider 6.75.0, using the solutions. Checker
> results: exercise 1 16/16, exercise 2 7/7, exercise 3 27/27 (every resource kept its original id). Exercise 4
> passed after one fix (see "Results").

## Why this lab

These lines from real job ads are what it practises:
- "Bring manually made network and firewall changes under Terraform control, reconciling drift without
  disrupting live services"
- "Terraform in a live environment, including importing existing resources and managing state and drift"

## Layout

```
labs/terraform-drift/
  clickops/create.sh    builds the environment by hand with the AWS CLI (the "console" work)
  clickops/drift.sh     exercise 2: six changes made outside Terraform
  clickops/cleanup.py   deletes everything the lab can create, managed or not
  starter/              copy this to work/ to begin: versions, variables, import blocks with TODOs
  solutions/            reference answers. Try first
  check.py              grades exercise 1, 2 or 3
  detect_drift.sh       exercise 4
  work/                 your working copy and its state (gitignored)
```

## Setup

From WSL, in `labs/terraform-drift/`:

```bash
aws sso login --profile aws-playground
export AWS_PROFILE=aws-playground
bash clickops/create.sh          # the "someone built it in the console" step
cp starter/*.tf work/            # create.sh already made work/ and wrote work/ids.auto.tfvars.json
cd work && terraform init && cd ..
```

## Exercise 1: import

Goal: every hand-made resource is in the state, and `terraform plan` shows no changes. Nothing created,
nothing replaced.

1. Fill in the `TODO` ids in `work/imports.tf`. The "Import" section at the bottom of each resource's page in
   the AWS provider docs gives the format. Most ids are the AWS id; four are not.
2. Let Terraform write the first draft of the code:
   ```bash
   cd work
   terraform plan -generate-config-out=generated.tf
   ```
3. Expect errors: in the live run the generated file (376 lines) failed with about 20. The generator writes
   every attribute it read back, including ones you cannot set. They fall into four groups:

   | Error | Example from the live run | Fix |
   |---|---|---|
   | `Value for unconfigurable attribute` / `Invalid or unknown key` | `arn`, `id`, `owner_id`, `tags_all`, `ipv6_cidr_block_association_id` | delete: AWS decides these |
   | `Conflicting configuration arguments` | `name` with `name_prefix = ""`; `availability_zone` with `availability_zone_id` | keep the one a human would write (`name`, `availability_zone`) |
   | Empty or zero values that fail validation | `ipv6_cidr_block = ""`, `enable_lni_at_device_index = 0` | delete |
   | Deprecated arguments | `inline_policy` on `aws_iam_role` (it is managed by `aws_iam_role_policy`) | delete |

   Then clean up until the plan says **13 to import, 0 to add, 0 to change, 0 to destroy**:
   - Delete what is left at its default. If a deletion makes the plan show a change, it was not a default:
     put it back.
   - Replace hard-coded ids with references (`vpc_id = aws_vpc.this.id`). Terraform then knows the order.
   - Rename it `main.tf` when you are happy.
4. `terraform apply`. It only imports.
5. Delete `imports.tf`. Import blocks are one-shot; exercise 3 changes the addresses they point at, and an
   import block whose target no longer exists is an error.
6. `python3 ../check.py 1`

<details><summary>Solution</summary>

`solutions/01-import/`: `imports.tf` has the four special ids, `main.tf` is a cleaned-up generated file.
The ids: route table association `<subnet-id>/<route-table-id>`; bucket versioning and public access block:
the bucket name; inline role policy `<role-name>:<policy-name>`.
</details>

Things to notice:
- `-generate-config-out` only writes code for import blocks whose resource has no code yet. It is a draft.
- The plan is your proof. "0 to change" means the code describes what exists. Anything else means the code is
  wrong, not AWS.
- The old way, `terraform import <address> <id>`, changes the state immediately and cannot be reviewed.
  Import blocks go through `plan` and code review like any change. Prefer them.

## Exercise 2: drift

```bash
bash clickops/drift.sh
```

Six things just changed outside Terraform. Here is what you know about each:

| # | What happened | The story | Your decision |
|---|---|---|---|
| 1 | SSH (22) opened to 0.0.0.0/0 on the app security group | On-call opened it to debug last night and forgot. No ticket | ? |
| 2 | Security group `owner` tag changed to `platform-team` | Approved in ticket OPS-12: the platform team owns it now | ? |
| 3 | Bucket versioning suspended | Someone wanted to save storage. Versioning is required by policy | ? |
| 4 | Default route to the internet gateway deleted | Deleted by mistake during an incident | ? |
| 5 | Role policy now also allows `s3:PutObject` | Approved in ticket APP-7: the app writes artifacts now | ? |
| 6 | A subnet `tfdrift-rogue` appeared in the VPC | Nobody knows who made it. Nothing uses it | ? |

Steps:
1. See the drift without risking anything:
   ```bash
   cd work
   terraform plan -refresh-only
   ```
   It shows how AWS differs from the **state**. How many of the six do you see? Why not all? (In the live run
   it listed six resources, but not the six changes: `aws_iam_role.app` and `aws_s3_bucket.artifacts` show up
   only because they mirror the inline policy and the versioning setting. The rogue subnet is missing.)
2. Now a normal `terraform plan`. It shows what apply would do to make AWS match the **code**. (Live run:
   4 to change. Changes 1 and 2 are one update of the same security group.)
3. For each change, decide **revert** (let apply undo it) or **accept** (change the code to match AWS).
4. Deal with the one that Terraform cannot see at all.
5. `terraform apply`, then `python3 ../check.py 2`.

<details><summary>Solution</summary>

- Revert 1, 3 and 4: the code is right, so `terraform apply` puts them back.
- Accept 2 and 5: change the code. On `aws_security_group.app` set `owner = "platform-team"` in its tags. In
  `aws_iam_role_policy.app_read` make `Action = ["s3:GetObject", "s3:PutObject"]`.
- 6 is not in the state, so neither plan shows it. Terraform only knows what it manages. Find it by its tags
  or by listing the VPC's subnets, check that nothing uses it, then delete it:
  `aws ec2 describe-subnets --filters Name=vpc-id,Values=<vpc> --query 'Subnets[].[SubnetId,Tags]'`, then
  `aws ec2 delete-subnet --subnet-id <id>`. (If it had been legitimate, you would import it instead.)
- Changes 1 and 2 hit the same security group in different ways: the rule is an attribute Terraform manages
  (inline `ingress` blocks), so it is reverted; the tag is accepted by changing code.
</details>

Things to notice:
- `plan -refresh-only` compares AWS with the **state**. `apply -refresh-only` writes what AWS has into the
  state without touching AWS. That "accepts" drift into the state but **not** into the code: the next normal
  plan will try to revert it again. Accepting drift for real means changing the code.
- A change that forces replacement (for example a security group's `description` or a subnet's `cidr_block`)
  must never be "fixed" by a casual apply: read the plan for `must be replaced`.
- `lifecycle { ignore_changes = [...] }` is the right tool when something else legitimately owns an
  attribute (an autoscaler setting `desired_capacity`, for instance). It is the wrong tool for hiding drift.

## Exercise 3: refactor without replacing anything

The code works, but the team wants it tidied up. Make all of these changes, and finish with a plan that has
**0 to add, 0 to change, 0 to destroy**:

1. Move the network (VPC, subnets, internet gateway, route table, associations) into `modules/network`, with
   the VPC at `module.network.aws_vpc.main`.
2. Turn the two subnets and two associations into one resource each with `for_each`, keyed `a` and `b`
   (`module.network.aws_subnet.public["a"]`, ...).
3. Replace the security group's inline rules with separate resources:
   `aws_vpc_security_group_ingress_rule.https`, `.postgres` and `aws_vpc_security_group_egress_rule.all`.
4. The app team now manages `tfdrift-app-role` in their own stack. Stop managing the role and its policy here
   **without deleting them**.

Then `terraform apply` and `python3 ../check.py 3`. The checker also confirms every resource kept its original
id. A changed id means it was destroyed and recreated, which is the outage this exercise is about.

Hints: `moved` blocks; `import` blocks for the rules (their id is `sgr-...`, see
`aws ec2 describe-security-group-rules`); a `removed` block with `lifecycle { destroy = false }`. And:
what does `aws_security_group` do with inline rules if the resource has no `ingress` or `egress` blocks at all?

<details><summary>Solution</summary>

`solutions/03-refactor/`: copy all of it into `work/` (replacing `main.tf`), keeping `versions.tf` and
`variables.tf`, then `terraform init` (new module) and `terraform plan`.

- `moved.tf`: one `moved` block per resource whose address changes. Without them, Terraform would destroy the
  old addresses and create new ones.
- Security group: with **no** `ingress`/`egress` blocks, Terraform stops managing inline rules but leaves
  them in AWS. The imported rule resources then own them. Setting `ingress = []` would instead mean "delete
  all rules". Never manage the same group's rules both ways: they keep undoing each other.
- `removed.tf`: the declarative `terraform state rm`. The plan shows "will no longer be managed", and it goes
  through review.
</details>

## Exercise 4: drift detection in CI

```bash
bash detect_drift.sh     # exit 0 = no drift, 2 = drift, 1 = error
```

Make a change by hand (for example `aws ec2 create-tags --resources <vpc> --tags Key=cost-center,Value=1234`),
run it again, then undo the change and run it once more. Live run: 0, then 2 naming
`module.network.aws_vpc.main`, then 0.

A trap found in the live run: `terraform plan -refresh-only -detailed-exitcode` exited **2 with no drift at all**
(Terraform 1.17.3). The plan JSON had an empty `resource_drift`, but a refresh-only plan still counts as "has
changes". So the script saves the plan and counts `resource_drift` in `terraform show -json` instead. A plain
`plan -detailed-exitcode` (not refresh-only) did exit 0 on the same state. Test your alerting on a clean state
before trusting it.
In CI you would run this on a schedule with read-only credentials (OIDC, as in the `eks-oidc` lab) and alert on
exit code 2. A read-only role is enough for `plan -refresh-only`; it never needs write access.

## Exercise 5 (optional drills)

**Lost state.** `mv work/terraform.tfstate /tmp/` and recover with import blocks only. How fast can you get
back to "no changes"? (This is why remote state with versioning matters.)

**Move state to S3.** Add a `backend "s3"` block with `use_lockfile = true` pointing at a versioned bucket,
then `terraform init -migrate-state`. Look at what `terraform state pull` shows before and after.

**State surgery.** `terraform state list`, `state show`, `state mv` (the imperative cousin of `moved`) and
`state rm` (the imperative cousin of `removed`). Know them, but prefer the blocks: they are reviewed.

## Cheat sheet

| Need | Use |
|---|---|
| Adopt an existing resource | `import` block + `terraform plan -generate-config-out=...` (TF 1.5+). Many at once: `for_each` on the import block (1.7+) |
| See drift without changing anything | `terraform plan -refresh-only` |
| Accept drift into the state only | `terraform apply -refresh-only` (the code still has to change, or the next plan reverts it) |
| Revert drift | fix nothing, `terraform apply` (the code is the truth) |
| Rename or move a resource or module | `moved` block (or `terraform state mv`) |
| Stop managing without deleting | `removed` block with `destroy = false` (TF 1.7+, or `terraform state rm`) |
| Something else owns an attribute | `lifecycle { ignore_changes = [attr] }` |
| Never delete this | `lifecycle { prevent_destroy = true }` |
| Recreate on purpose | `terraform apply -replace=ADDRESS` (not the old `taint`) |
| Drift check in CI | `plan -refresh-only -out=p`, then count `resource_drift` in `terraform show -json p` (see exercise 4 for why not `-detailed-exitcode`) |
| Two people applying at once | remote state with locking (`use_lockfile = true` on S3, TF 1.10+) |

Gotchas worth saying in an interview:
- **Drift vs unmanaged.** Terraform only sees what is in its state. A resource created by hand next to managed
  ones is invisible to `plan`. Finding those takes tagging rules, AWS Config, or comparing an inventory.
- **ForceNew attributes.** Some changes cannot be made in place (security group `name`/`description`, subnet
  `cidr_block`/`availability_zone`, bucket name). Always read the plan for `must be replaced`.
- **Inline vs separate rules.** `aws_security_group` inline rules and `aws_vpc_security_group_*_rule` resources
  on the same group fight each other. The same goes for `aws_route_table` inline routes vs `aws_route`.
- **tags vs tags_all.** Provider `default_tags` appear in `tags_all`. Adding them later makes every imported
  resource show a change. Decide before importing.
- **count vs for_each.** Removing an item from a `count` list shifts the indexes and replaces everything after
  it. `for_each` keys are stable.
- **The state holds secrets.** Values like generated passwords are in the state in plain text. Encrypt the
  bucket, restrict who can read it.

## Questions to practise answering aloud

1. You inherit an AWS account built by hand. How do you bring it under Terraform without an outage?
2. What is the difference between `terraform plan` and `terraform plan -refresh-only`?
3. `terraform apply -refresh-only` "fixed" the drift. Why does the next plan still want to change things?
4. How would you detect drift continuously, and who gets alerted?
5. Someone changed a security group in the console during an incident. Do you revert it? How do you decide?
6. You rename a resource in code. What happens on the next apply, and how do you prevent it?
7. What is the difference between `moved` and `terraform state mv`? Between `removed` and `state rm`?
8. A plan says `must be replaced` on a production database. What do you do?
9. Why prefer `for_each` over `count` for things like subnets?
10. How do you stop two engineers from corrupting the state by applying at the same time?
11. Your state file is lost. How do you recover?
12. Which drift should be accepted into code rather than reverted, and how do you make that auditable?

## Tear down

```bash
cd work && terraform destroy && cd ..   # removes what Terraform manages
python3 clickops/cleanup.py             # removes the rest (the IAM role after exercise 3, a rogue subnet, ...)
```

`cleanup.py` works with or without state: it deletes VPCs tagged `lab=tf-drift` and everything in them, the
bucket `tfdrift-<account>-artifacts` (all versions) and the role `tfdrift-app-role`. Running only `cleanup.py`
is fine too; then delete `work/` before the next round.
