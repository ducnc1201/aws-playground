# Lab: EKS + Terraform + GitHub Actions (OIDC)

Cheap EKS + Terraform + GitHub Actions (OIDC) lab. Design and cost model: [PLAN.md](PLAN.md).
Account and profile setup is shared by all labs: see the [repo README](../../README.md#accounts-and-profiles).

All paths below are relative to this directory, `labs/eks-oidc/`.

```
bootstrap/   permanent (~$0.10/mo): state bucket, GitHub OIDC provider, CI roles, ECR, budget
eks/         ephemeral (~$0.14/hr):  VPC, EKS, Spot nodes, access entries, optional Pod Identity demo
app/         demo web page + API (stdlib Python, UI in app/static) + Dockerfile
k8s/         manifests deployed by CI
```
The workflows live at the repo root, in `.github/workflows/` (GitHub only reads them there), and point into this directory:
```
terraform-pr.yml      fmt, validate, tflint, trivy, plan comment on PRs (role: gha-plan)
terraform-apply.yml   manual apply/destroy, gated by the `lab` environment (role: gha-apply)
nightly-destroy.yml   safety-net destroy at 17:00 UTC (role: gha-apply via `lab-destroy`)
deploy-app.yml        build -> ECR, optional deploy to EKS (role: gha-deploy)
```

## Before you start
Do these once, in this order. Sections 1 and 2 assume all of it is done.

1. **Tools in WSL**: `terraform` >= 1.10 (the S3 backend uses native locking), AWS CLI v2, `gh` (signed in:
   `gh auth status`), `kubectl`. Docker is not needed locally; CI builds the image.
2. **AWS accounts** (done here): an Organization, the `aws-playground-lab` member account, and an Identity
   Center user with the `AdministratorAccess` permission set assigned to that account. Do not use the root
   user for lab work. (The root user also cannot be an EKS access-entry principal.)
3. **Sign in and check the account** before any `terraform` command. A wrong account is the most expensive
   mistake here (see Lessons learned):
   ```bash
   aws sso login --profile aws-playground && export AWS_PROFILE=aws-playground
   aws sts get-caller-identity --query Account --output text    # must print 575936991244
   ```
4. **GitHub repo**: create it (private is fine), push this code to `main`, and write down `OWNER/REPO`.
   Then read its OIDC subject format; you need it for `github_sub_prefix` in step 1:
   ```bash
   gh api repos/OWNER/REPO/actions/oidc/customization/sub --jq .sub_claim_prefix
   ```
   If this prints `repo:OWNER@<id>/REPO@<id>` (repos created after 2026-07-15), use that whole string.
   If it prints `null` or `repo:OWNER/REPO`, leave `github_sub_prefix` out.
5. **Values to have ready**: your alert e-mail address (the budget sends mail there), the member account id,
   and the SSO admin role ARN (`aws iam list-roles --query "Roles[?contains(RoleName,'AWSReservedSSO_AdministratorAccess')].Arn" --output text`),
   which goes into `ADMIN_PRINCIPAL_ARNS` in step 2.
6. **Expect this order**: bootstrap (local, about 2 min) > GitHub variables and environments > `apply`
   workflow (about 12 min) > `deploy-app` > use > `destroy`. Nothing in `eks/` works before bootstrap, and
   the deploy part of `deploy-app` (`deploy=true`) fails until the cluster exists. Building the image works
   without it.
7. **Cost**: bootstrap is about $0.10/month; the cluster is about $0.14/hour while it exists. Decide when you
   will destroy it before you start it.

## 1. Bootstrap (once, local)
```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # edit: github_org, github_repo, alert_email,
                                               # allowed_account_id (member account), github_sub_prefix
# github_sub_prefix: repos created after 2026-07-15 have IMMUTABLE OIDC subjects (owner/repo IDs in `sub`).
# Wrong value => Actions fails with "Not authorized to perform sts:AssumeRoleWithWebIdentity".
#   gh api repos/OWNER/REPO/actions/oidc/customization/sub --jq .sub_claim_prefix
export AWS_PROFILE=aws-playground              # check: aws sts get-caller-identity shows the MEMBER account
terraform init && terraform apply
cp backend.tf.example backend.tf               # put the state_bucket output in it
terraform init -migrate-state
terraform output github_variables
```

## 2. GitHub settings
- Repository **variables** (Settings > Secrets and variables > Actions > Variables), from `github_variables`:
  `TF_STATE_BUCKET`, `ECR_REPOSITORY`, `AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN`, `AWS_DEPLOY_ROLE_ARN`.
  Also `ADMIN_PRINCIPAL_ARNS` = JSON list, the SSO admin role in the member account:
  `["arn:aws:iam::575936991244:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AdministratorAccess_0e83b6a6d8405056"]`.
  If `kubectl` later fails to authenticate, retry without the `aws-reserved/sso.amazonaws.com/` path
  (EKS docs allow a path in access entries, but that is unverified here). Recreating the Identity Center
  assignment changes the role name suffix.
  Optional: `ENABLE_POD_IDENTITY_DEMO` = `true`, and on top of it `ENABLE_RDS_DEMO` = `true` (a database, see
  section 3: it adds about 10 minutes and may cost money).
- Environments: `lab` (required reviewer = you) and `lab-destroy` (no reviewer, deployment branches: `main` only).
- No AWS secrets are needed anywhere. That is the point of OIDC.

## How GitHub Actions logs in to AWS (OIDC)

No workflow in this repo holds an AWS access key. Each job proves who it is with a short-lived token that GitHub
signs, and AWS swaps it for temporary credentials for one specific role. AWS decides which role a job may take
by looking at **who the token says is asking** (the `sub` claim), not at any secret the job knows.

```
 job (your workflow)             GitHub OIDC issuer                       AWS (STS + IAM)
                                 token.actions.githubusercontent.com
   |  1. "token for audience sts.amazonaws.com, please"  |
   | --------------------------------------------------> |
   |  2. signed JWT: sub, aud, iss, repository, ref, sha |
   | <-------------------------------------------------- |
   |  3. AssumeRoleWithWebIdentity(role ARN, JWT)                         |
   | -------------------------------------------------------------------> |
   |                  4. verify the signature with GitHub's public keys   |
   |                     (through the IAM OIDC provider)                  |
   |                  5. check the role's trust policy: aud AND sub match |
   |  6. temporary credentials (1 hour) for THAT role only                |
   | <------------------------------------------------------------------- |
   |  7. aws, terraform, docker push and kubectl use those credentials
```

**The four pieces, and where each lives**

| Piece | What it does | Where |
|---|---|---|
| `permissions: id-token: write` | Lets the job ask GitHub for an OIDC token at all. Without it there is no token, so nothing to send to AWS. | each workflow's `permissions:` block |
| `aws-actions/configure-aws-credentials` | Does steps 1 to 3 and exports the credentials as environment variables for the later steps. You only give it `role-to-assume`. | the first AWS step of each job |
| IAM OIDC provider | Tells AWS "tokens issued by `token.actions.githubusercontent.com` for audience `sts.amazonaws.com` are worth checking". One per account. It trusts the issuer, not any particular repo. | `bootstrap/github_oidc.tf` (`aws_iam_openid_connect_provider`) |
| Role trust policy | The real access control. Lets `sts:AssumeRoleWithWebIdentity` through only if `aud` is exactly `sts.amazonaws.com` **and** `sub` is exactly one of the listed strings. | `bootstrap/github_oidc.tf` (`trust_subjects` and the `trust` policy documents) |

The role's **permissions policy** (what it may do once assumed) is separate and lives in
`bootstrap/iam_policies.tf`. The trust policy answers "who may become this role", the permissions policy answers
"what can this role do".

**Which workflow gets which role.** The `sub` the job presents depends on how the job runs, so each role trusts
one situation. `<prefix>` is `repo:OWNER/REPO`, or `repo:OWNER@ID/REPO@ID` for repos created after 2026-07-15
(`github_sub_prefix`).

| Workflow (job) | How it runs | `sub` in its token | Role it assumes | What that role may do |
|---|---|---|---|---|
| `terraform-pr` (`plan-eks`) | a pull request from this repo | `<prefix>:pull_request` | `gha-plan` | read-only, plus the state lock file |
| `terraform-apply` | manual run, job has `environment: lab` | `<prefix>:environment:lab` | `gha-apply` | create and destroy exactly the `eks/` stack |
| `nightly-destroy` | schedule, job has `environment: lab-destroy` | `<prefix>:environment:lab-destroy` | `gha-apply` | the same role; this workflow only ever runs `destroy` |
| `deploy-app` | push to `main`, or a manual run on `main`; no `environment:` | `<prefix>:ref:refs/heads/main` | `gha-deploy` | push to ECR, describe the cluster, and (via an EKS access entry) manage the `demo` namespace only |

Things to notice:
- `terraform-apply` and `nightly-destroy` share a role but arrive through different **environments**, and the
  role trusts both names. The environment's protection rules (a required reviewer on `lab`) run *before* the job
  gets its token, so the approval gate and the AWS trust are the same switch.
- `deploy-app` deliberately has no `environment:`. Adding one would change its `sub` to
  `<prefix>:environment:...` and the `gha-deploy` trust (`ref:refs/heads/main`) would stop matching.
- The static checks in `terraform-pr` never touch AWS. Only the plan job requests a token, and PRs from forks
  cannot get one, so they are skipped.
- `aud` is checked too. A token minted for another audience is refused even if its `sub` matches.

**What a token looks like.** A JWT whose payload carries claims like these (the demo page shows the real ones from
the deploy that created the pod, in its "receipt"):
```
iss  https://token.actions.githubusercontent.com
aud  sts.amazonaws.com
sub  repo:OWNER@111/REPO@222:ref:refs/heads/main      <- the only claim the trust policy needs beyond aud
repository, ref, sha, workflow, job_workflow_ref, run_id, actor, event_name, iat, exp
```
Only `sub` and `aud` are matched here. You could also pin `job_workflow_ref` (an exact workflow file and ref) for
tighter control.

**Why it is safe, and what to never do**
- Nothing to steal: no key in GitHub secrets, no key in the repo, and the token and credentials expire on their own
  (the credentials after about an hour).
- Never use a wildcard like `repo:OWNER/*` in `sub`: any repo of that owner could then assume the role.
  Trust the exact string each role needs.
- Keep one role per purpose, so a compromised or misconfigured plan job cannot apply.
- Role ARNs are not secret, so they are repository **variables**, not secrets.

**Check it yourself**
```bash
# who may become each role? (the trust policy)
aws iam get-role --role-name aws-playground-gha-deploy --query Role.AssumeRolePolicyDocument
# the OIDC provider (issuer URL and audience)
aws iam list-open-id-connect-providers
aws iam get-open-id-connect-provider --open-id-connect-provider-arn <arn from the list>
# which role did the job really get? Look at a run's log, or add a step:
aws sts get-caller-identity
```
For the token itself, run `deploy-app` and read the receipt on the demo page: it is fetched and decoded by the
workflow's "write deploy receipt" step, and shows exactly the `sub` and `aud` AWS compared against the trust policy.

**When the login fails**

| What you see in the run | Likely cause | Check |
|---|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | the token reached AWS but the trust policy refused it: the `sub` differs from the role's, or the role is in a different account than the variable points at | compare the `sub` from the receipt (or the job's context: pull request, environment, branch) with `trust_subjects` in `bootstrap/github_oidc.tf` and `github_sub_prefix` |
| `Could not assume role with OIDC: The web identity token provided could not be validated` | seen here when the OIDC provider and roles had been destroyed: AWS could not validate the token at all | `aws iam list-open-id-connect-providers` and the role must exist in the same account as the ARN variable |
| no token / "credentials could not be loaded" style errors | the job lacks `permissions: id-token: write` (not reproduced here), or it is a PR from a fork, which gets no token | the workflow's `permissions:` block; run from a branch in this repo |
| works on `main`, fails on a PR (or the reverse) | a different `sub` means a different role, or no role | the table above |

The lessons below ("GitHub OIDC") explain how each of these was hit while building this lab.

## 3. Use the cluster
Actions > terraform-apply > Run workflow > `apply` (about 12 min). Then deploy with deploy-app (manual run).
```bash
aws eks update-kubeconfig --region us-east-1 --name aws-playground-lab
kubectl -n demo port-forward svc/hello 8080:80
```
Open http://localhost:8080 for the demo page. It explains, step by step, how the code got here
(GitHub OIDC to AWS), how the pod calls AWS (Pod Identity) and, optionally, how it logs in to a database
(RDS IAM authentication), and has buttons that make real calls as the pod: who am I, list and read the demo
bucket (allowed), and three calls IAM refuses (list all buckets, write, read the state bucket). "Run all, in
order" runs them in sequence.

- The **deploy receipt** shows the decoded claims of a GitHub OIDC token (`sub`, `aud`, `iss`, repo, ref, sha,
  run id), fetched and decoded by the deploy-app workflow and stored as the `deploy-info` ConfigMap. The token
  itself is never printed or stored. The page shows no secrets: no Pod Identity token, no temporary keys.
- The Pod Identity cards need `ENABLE_POD_IDENTITY_DEMO=true` and a re-apply. deploy-app injects
  `S3_BUCKET=aws-playground-lab-podid-<ACCOUNT_ID>` into the pods. Without the demo they report
  `NoCredentialsError` or `NoSuchBucket`, which is a lesson too.
- If the receipt is empty, the pod was not deployed by the workflow or the ConfigMap step failed (that step is
  allowed to fail without failing the deploy; check the run log).

### Optional: a database with no password (RDS IAM authentication)
**Can OIDC work between EKS and RDS?** Not directly: RDS does not accept an OIDC token. What works is IAM
database authentication, and the pod reaches it through the same identity chain as everything else here:
the pod gets role credentials (Pod Identity), uses them to sign a 15 minute login token
(`generate_db_auth_token`, a purely local SigV4 signature), and PostgreSQL accepts the token as the password
over TLS. RDS asks IAM whether that role may `rds-db:connect` as that database user. (IRSA, the older
mechanism, is the one that uses the cluster's OIDC provider. Pod Identity replaces it and works the same way
for RDS.)

Turn it on: set the repo variable `ENABLE_RDS_DEMO=true` (needs `ENABLE_POD_IDENTITY_DEMO=true`), **re-apply
`bootstrap/`** once (the CI roles gain RDS, Secrets Manager and KMS permissions), then run `terraform-apply`
and `deploy-app`. The demo page gets a "Part 3" with five calls:

| Call | Expected | What it shows |
|---|---|---|
| Sign a login token | allowed | The token is local, 15 minutes, and its signature is never displayed |
| Log in with the token | allowed | TLS verified against the RDS CA bundle; the user has no password (`rds_iam`) |
| Write and read a row | allowed | Ordinary SQL; table privileges are a separate layer from the right to log in |
| Log in as `other_iam` | denied | Same role, same database, but the policy lists only `app_iam` |
| Log in with a guessed password | denied | An `rds_iam` user has no password to guess |

How it is wired (all in `eks/rds.tf`): a `db.t4g.micro` PostgreSQL 16 instance, Single-AZ, 20 GB gp2, in the
cluster VPC, not public, reachable only from the cluster security group, no backups, no final snapshot. RDS
creates the admin password itself in Secrets Manager (`manage_master_user_password`), so it is never in
Terraform state or in the repo, and it is deleted with the instance. The app's role (`s3-reader`) gets only
`rds-db:connect` for `app_iam`. A separate one-shot Job, ServiceAccount `db-init` with its own role, is the only
identity that can read the admin secret; it creates `app_iam` and `other_iam` (no passwords, `GRANT rds_iam`) and
the `visits` table. `deploy-app` finds the instance by name, passes its endpoint to the pods and runs that Job.
No database password exists anywhere you can read it.

Cost: `db.t4g.micro` Single-AZ with 20 GB of gp2 is exactly what the AWS Free plan and the legacy 12-month Free
Tier cover, but I could not confirm this account is on either: the Free Tier API returned no plan data for it
(a member account created through Organizations may be on the paid plan). Without the free allowance it is about
$0.016/hour plus roughly $2.30/month for storage while it exists. It lives in the ephemeral `eks/` stack, so the
normal `destroy` removes it; check the RDS console for any instance left over.

Status: run end to end on 2026-12-07. `terraform-apply` created the instance (about 10 extra minutes), `deploy-app`
ran the `db-init` Job, and all five calls behaved as in the table, from the browser too: TLS on, `app_iam` a member
of `rds_iam`, rows written by both pods visible to each other, `other_iam` and a guessed password refused with
`28000 PAM authentication failed`. After `destroy` there was no instance, subnet group, security group or secret
left (the managed admin secret is gone, even from the pending-deletion list). One bug only a real run could find:
`pg8000` 1.31.2 crashed with `AttributeError: module 'scramp' has no attribute 'make_channel_binding'` on the first
TLS login, because scramp 1.5.0 removed that function while pg8000 only requires `scramp>=1.4.5`. It is pinned in
`app/requirements.txt`. What was not isolated: the denial for `other_iam` is attributed to the IAM policy (the
token is valid and the user is IAM-enabled, so nothing else differs), but RDS returns the same message for any
failed IAM login, so it is not proven by removing the permission.

Plain endpoints for curl: `/healthz`, `/s3` (list keys), `/s3/hello.txt` (object content, first 1 MiB; 404 if
the key is missing, 403 if denied), and `/` returns JSON `{pod, version}` unless the client asks for HTML.
```bash
curl localhost:8080/s3
curl localhost:8080/s3/hello.txt
```

## 4. Tear down (always)

### a. After every session: destroy the cluster
Actions > terraform-apply > `destroy`. The nightly job is only a backstop.
Then check for leftovers (EC2 instances, volumes, load balancers, NAT gateways, Elastic IPs, EKS clusters):
```bash
aws eks list-clusters --query clusters --output text
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].InstanceId' --output text
aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId' --output text
aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier' --output text   # the optional demo database
```
Empty output means nothing is billing. `bootstrap/` (about $0.10/month) can stay.

### b. Finished with the lab: remove bootstrap too
Only after (a) is done. Destroy `eks/` first: the `destroy` workflow needs the apply role and the state
bucket, and both disappear with bootstrap.

1. `cd bootstrap && terraform destroy`. It removes 17 of 18 resources, then **fails on the state bucket**:
   ```
   Error: deleting S3 Bucket (aws-playground-tfstate-...): ... BucketNotEmpty:
   The bucket you tried to delete is not empty. You must delete all versions in the bucket.
   ```
   This is expected, not a mistake. The bucket is versioned, so even after the objects are deleted the old
   versions and delete markers remain, and the bucket has `force_destroy = false` on purpose so a stray
   `destroy` cannot wipe your state history.
2. Empty and delete the bucket by hand. This is permanent: it deletes every state version, including the
   `bootstrap` state itself, which lives in this bucket (so running `terraform destroy` again would find
   nothing and leave the bucket behind). Check the account first.
   ```bash
   B=aws-playground-tfstate-575936991244
   aws sts get-caller-identity --query Account --output text      # 575936991244
   for kind in Versions DeleteMarkers; do
     aws s3api list-object-versions --bucket $B --max-items 1000 \
       --query "{Objects: $kind[].{Key:Key,VersionId:VersionId}}" --output json > /tmp/del.json
     [ "$(python3 -c 'import json;print(len(json.load(open("/tmp/del.json"))["Objects"] or []))')" -gt 0 ] \
       && aws s3api delete-objects --bucket $B --delete file:///tmp/del.json --query 'length(Deleted)' --output text
   done
   aws s3api delete-bucket --bucket $B
   ```
   `delete-objects` takes at most 1000 keys; with more, repeat the loop until it deletes nothing.
3. Verify: `aws s3api head-bucket --bucket $B` must say `404 Not Found`; `aws iam list-roles` shows no
   `aws-playground-*` roles; `aws iam list-open-id-connect-providers` is empty.
4. Clean up the rest: delete the local `bootstrap/backend.tf` and `terraform.tfvars` (git-ignored), and, unless you will
   re-bootstrap, the five GitHub repository variables, which now point at deleted resources. Also delete
   `bootstrap/.terraform/terraform.tfstate` (a cache of the old S3 backend). If you keep it, the next
   `terraform apply` stops with "Backend initialization required ... Unsetting the previously set backend",
   and even `terraform init -reconfigure` did not clear it here. The role ARNs and bucket name come back
   identical on re-bootstrap, so the GitHub variables can simply stay.

What you lose by removing bootstrap: the **budget alert** (`aws-playground-monthly`) goes with it, so nothing
mails you about spend any more, and the GitHub workflows fail until you run bootstrap again and update the
variables. To start over, repeat sections 1 and 2.

Do not delete the state bucket, the ECR repo or the state object by hand while Terraform still manages them;
see "Cleanup done by hand breaks Terraform" and "Recovering lost Terraform state" below.

## Lessons learned

Problems hit while building this lab, and what to do about each.

**Accounts and identity**
- Keep the management account empty. Bootstrap was first applied there by mistake, then moved to the
  member account (destroy, re-apply, migrate state). `allowed_account_id` in the provider makes Terraform
  refuse to run against the wrong account, so set it from day one.
- Identity Center users sign in through the access portal (`https://<directory>.awsapps.com/start`), not
  the IAM-user sign-in page. A `lab-admin` Identity Center user will fail there with a confusing error.
- Use an SSO profile (`aws sso login`) for lab work. Root credentials in `default` or in any profile used
  by tools are a liability; `mgmt-root` exists only for Organizations, billing and Identity Center.
- The root user cannot be an EKS access-entry principal.

**GitHub OIDC**
- "Not authorized to perform sts:AssumeRoleWithWebIdentity" has two usual causes here: the role lives in a
  different account than the one the variable points at, or the `sub` claim differs from the trust policy.
- Repos created after 2026-07-15 use immutable subjects, `repo:OWNER@OWNER_ID/REPO@REPO_ID:...`. Read the
  real prefix with `gh api repos/OWNER/REPO/actions/oidc/customization/sub --jq .sub_claim_prefix`.
- The `sub` depends on the job: `:pull_request`, `:environment:<name>` (when the job sets `environment:`),
  or `:ref:refs/heads/main`. Trust exactly the one each role needs: plan trusts PRs, apply trusts the
  environments, deploy trusts main. A job that adds `environment:` changes its `sub` and breaks a
  ref-based trust.
- Use repository **variables**, not secrets, for role ARNs. There is nothing secret in them.

**IAM for a scoped CI role**
- Creating an EKS node group makes EKS call `iam:GetRole` on its service-linked role using the caller's
  credentials. For a role that does not exist yet, IAM authorizes against the path-less ARN
  (`role/AWSServiceRole...`), not `role/aws-service-role/...`. Allow both ARN forms.
- Verify a policy with `aws iam simulate-principal-policy` before burning a 12-minute apply on it.
- Scope `iam:AttachRolePolicy` with an `iam:PolicyARN` allow-list, and scope role names to
  `role/aws-playground-eks-*`. A deny on other regions needs `not_actions` for global services.

**EKS**
- Use access entries (API auth mode), not `aws-auth`. Set `bootstrap_cluster_creator_admin_permissions =
  false` and grant admin explicitly, so who has access is visible in code.
- Set `upgrade_policy` to STANDARD. A cluster left on an old version moves into extended support at about
  6x the control-plane price.
- Public subnets only and no NAT gateway saves about $33/month. Spot `t3.medium` nodes are enough.
- The deploy role needs only `eks:DescribeCluster` in AWS plus a namespace-scoped
  `AmazonEKSAdminPolicy` access entry for the `demo` namespace, which keeps in-cluster rights out of IAM.
- Pod Identity needs the `eks-pod-identity-agent` add-on and an association per ServiceAccount. Pods then
  get credentials with no annotations and no OIDC provider for the cluster. The demo shows both sides:
  `/s3` works, while `list_buckets` is denied.

**ECR and deploys**
- Immutable tags plus a commit-SHA tag means a push-triggered run and a manual run for the same commit
  collide ("tag already exists"). Skip the build if the image exists, and use a `concurrency` group.
- Image storage is the only thing that survives a destroy, about $0.04/month. Keep a lifecycle policy
  (keep last 5); it runs asynchronously, so old images linger for a day.

**Cost and cleanup**
- A session costs roughly $0.14/hour while the cluster is up (control plane $0.10, Spot node ~$0.025,
  public IPv4 $0.01, EBS). Forgetting it for a month is about $100.
- Always destroy via the workflow, then audit across all regions: EKS, EC2, EBS, snapshots, Elastic IPs,
  NAT gateways, load balancers, VPC endpoints, network interfaces, log groups. K8s-created load balancers
  are not in Terraform state; the destroy workflow removes them before `terraform destroy`.
- The nightly destroy is a backstop. GitHub pauses scheduled workflows after 60 days without repo activity.
- Billing and Cost Explorer lag about 24 hours; judge a session by the budget alerts and tomorrow's bill.

**Working with Terraform and tooling**
- `terraform validate` in `bootstrap/` needs the backend to be reachable. If `backend.tf` points at a
  bucket in another account it fails with 403; validate a copy without `backend.tf` (or `init -backend=false`).
- Keep `terraform.tfvars` and `backend.tf` out of git (they hold account IDs and the immutable subject
  prefix). Do not run `git init` inside a subfolder; a nested repo hides files from the root repo.
- Use a `.gitignore` before the first `git add -A` (`__pycache__/`, `*.pyc`, state, tfvars).
- `kubectl` installed via snap is on `/snap/bin`, which non-interactive WSL shells do not have in `PATH`.

**Cleanup done by hand breaks Terraform**
- Deleting the ECR repo and the state object `bootstrap/terraform.tfstate` in the console left the real
  resources (OIDC provider, roles, budget, state bucket) in AWS while Terraform's state was empty. The next
  `terraform apply` planned to create all 18 resources, created two, and failed on the rest with
  `EntityAlreadyExists`, `BucketAlreadyExists` and `DuplicateRecordException`.
- Never delete the live `terraform.tfstate` in S3. To remove resources use `terraform destroy`, or leave them:
  the permanent stack costs about $0.10/month and the ECR images about $0.04/month.
- Because the state bucket is versioned, this is recoverable. See "Recovering lost Terraform state" below.

**Not exercised yet**
- The PR plan workflow (`terraform-pr.yml`) has not been run on a real pull request.
- The `lab` environment still needs the required-reviewer rule set in GitHub (the README says it should have one).
- Nothing else from the RDS demo: it was applied, tested and destroyed once (see its Status above). Not
  checked: whether this account's plan makes the instance free (the Free Tier API had no data for it), and the
  exact bill; look at Cost Explorer for 2026-12-07 after a day or two.

## Recovering lost Terraform state

Symptom: `terraform plan` wants to **create** resources you know exist, and `apply` then fails with
`EntityAlreadyExists`, `BucketAlreadyExists` or `DuplicateRecordException`. Usually the state object in S3
was deleted or replaced by an empty one. The state bucket is versioned, so older versions are still there.
The commands below use the `bootstrap` stack; for the cluster stack use the key `eks/terraform.tfstate`
and the `eks/` directory (its state is empty on purpose after a destroy, so only do this if you expected
resources in it).

1. **Stop.** Do not run `apply` again. Sign in and check the account:
   ```bash
   export AWS_PROFILE=aws-playground AWS_PAGER=""
   aws sts get-caller-identity --query Account --output text   # 575936991244
   B=aws-playground-tfstate-575936991244
   KEY=bootstrap/terraform.tfstate
   (cd bootstrap && terraform state list)                      # empty or short = state was lost
   ```
2. **Find the last good version.** A healthy bootstrap state is tens of KB with 18 managed resources; an empty
   one is about 180 bytes. Delete markers show someone deleted the object.
   ```bash
   aws s3api list-object-versions --bucket $B --prefix $KEY \
     --query "Versions[?Key=='$KEY'].[VersionId,LastModified,Size,IsLatest]" --output table
   aws s3api list-object-versions --bucket $B --prefix $KEY \
     --query "DeleteMarkers[?Key=='$KEY'].[VersionId,LastModified]" --output table
   GOOD=<VersionId of the newest large version>
   ```
   Optional, to see who did it: CloudTrail event history for `DeleteRepository`, `DeleteRole` etc. shows the
   user agent (a browser means the console). S3 object deletes are not logged unless data events are on.
3. **Dry-run the restore** in a scratch directory. Nothing in AWS or the real state changes. Expect
   "No changes". If it wants to create or change things, pick another version, or see step 6.
   ```bash
   mkdir /tmp/statecheck && cd /tmp/statecheck
   cp <lab>/bootstrap/*.tf <lab>/bootstrap/terraform.tfvars <lab>/bootstrap/.terraform.lock.hcl .   # <lab> = labs/eks-oidc
   rm -f backend.tf                                            # use a local state file here
   aws s3api get-object --bucket $B --key $KEY --version-id $GOOD terraform.tfstate
   terraform init && terraform plan -lock=false
   ```
4. **Restore it** by copying that version over the current one. This creates a new version and keeps the
   others, so it is reversible. Make sure no lock is held (`$KEY.tflock` should not exist).
   ```bash
   aws s3api copy-object --bucket $B --key $KEY --copy-source "$B/$KEY?versionId=$GOOD"
   ```
5. **Verify** with the real backend: `cd bootstrap && terraform plan` must say "No changes".
   Resources recreated meanwhile under the same name (for example an ECR repo you deleted and Terraform
   re-created) are fine: Terraform finds them by name.
6. **If no good version exists** (the bucket was emptied or versioning was off): rebuild the state with
   `terraform import` for each resource, or `import {}` blocks. The IDs are shown in the errors above and
   by `aws iam list-open-id-connect-providers`, `aws iam list-roles`, `aws budgets describe-budgets`. The
   18 resources are listed in `terraform plan` output on an empty state. Last resort: delete the remaining
   resources by hand and re-run `terraform apply`. Never delete the state bucket's versions before you
   are sure you do not need them.
7. If a run died and left a lock: `terraform force-unlock <LOCK_ID>` (the ID is printed in the error).
   Only when you are sure nothing is still running.

## Local alternative (no CI)
```bash
cd eks && cp backend.hcl.example backend.hcl   # edit bucket
terraform init -backend-config=backend.hcl
terraform apply -var='admin_principal_arns=["arn:aws:iam::575936991244:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AdministratorAccess_0e83b6a6d8405056"]'
```
