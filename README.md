# aws-playground

Cheap EKS + Terraform + GitHub Actions (OIDC) lab. Design and cost model: [PLAN.md](PLAN.md).

```
bootstrap/   permanent (~$0.10/mo): state bucket, GitHub OIDC provider, CI roles, ECR, budget
eks/         ephemeral (~$0.14/hr):  VPC, EKS, Spot nodes, access entries, optional Pod Identity demo
app/         demo web page + API (stdlib Python, UI in app/static) + Dockerfile
k8s/         manifests deployed by CI
.github/workflows/
  terraform-pr.yml      fmt, validate, tflint, trivy, plan comment on PRs (role: gha-plan)
  terraform-apply.yml   manual apply/destroy, gated by the `lab` environment (role: gha-apply)
  nightly-destroy.yml   safety-net destroy at 17:00 UTC (role: gha-apply via `lab-destroy`)
  deploy-app.yml        build -> ECR, optional deploy to EKS (role: gha-deploy)
```

## Accounts and profiles
```
Management account 636935738545   Organizations, billing, IAM Identity Center only (profile: mgmt-root)
└─ Member account  575936991244   aws-playground-lab: everything in this repo (profile: aws-playground)
```
Run Terraform from WSL, signed in to the member account through Identity Center:
```bash
aws sso login --profile aws-playground
export AWS_PROFILE=aws-playground
aws sts get-caller-identity   # must show account 575936991244 and AWSReservedSSO_AdministratorAccess_...
```
The SSO session lasts up to the permission set's session duration (8 h); run `aws sso login` again after it expires.

## Before you start
1. Done: Organizations, the `aws-playground-lab` member account, an Identity Center user with the
   `AdministratorAccess` permission set assigned to that account. Do not use the root user for lab work.
   (The root user also cannot be an EKS access-entry principal.)
2. Create a GitHub repo and note `OWNER/REPO`.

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
  Optional: `ENABLE_POD_IDENTITY_DEMO` = `true`.
- Environments: `lab` (required reviewer = you) and `lab-destroy` (no reviewer, deployment branches: `main` only).
- No AWS secrets are needed anywhere. That is the point of OIDC.

## 3. Use the cluster
Actions > terraform-apply > Run workflow > `apply` (about 12 min). Then deploy with deploy-app (manual run).
```bash
aws eks update-kubeconfig --region us-east-1 --name aws-playground-lab
kubectl -n demo port-forward svc/hello 8080:80
```
Open http://localhost:8080 for the demo page. It explains, step by step, how the code got here
(GitHub OIDC to AWS) and how the pod calls AWS (Pod Identity), and has buttons that make real AWS calls as the
pod: who am I, list and read the demo bucket (allowed), and three calls IAM refuses (list all buckets, write,
read the state bucket). "Run all, in order" runs them in sequence.

- The **deploy receipt** shows the decoded claims of a GitHub OIDC token (`sub`, `aud`, `iss`, repo, ref, sha,
  run id), fetched and decoded by the deploy-app workflow and stored as the `deploy-info` ConfigMap. The token
  itself is never printed or stored. The page shows no secrets: no Pod Identity token, no temporary keys.
- The Pod Identity cards need `ENABLE_POD_IDENTITY_DEMO=true` and a re-apply. deploy-app injects
  `S3_BUCKET=aws-playground-lab-podid-<ACCOUNT_ID>` into the pods. Without the demo they report
  `NoCredentialsError` or `NoSuchBucket`, which is a lesson too.
- If the receipt is empty, the pod was not deployed by the workflow or the ConfigMap step failed (that step is
  allowed to fail without failing the deploy; check the run log).

Plain endpoints for curl: `/healthz`, `/s3` (list keys), `/s3/hello.txt` (object content, first 1 MiB; 404 if
the key is missing, 403 if denied), and `/` returns JSON `{pod, version}` unless the client asks for HTML.
```bash
curl localhost:8080/s3
curl localhost:8080/s3/hello.txt
```

## 4. Tear down (always)
Actions > terraform-apply > `destroy`. The nightly job is only a backstop.
Then check the console for leftover EC2 instances, volumes, load balancers, NAT gateways, Elastic IPs.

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

**Not exercised yet**
- The PR plan workflow (`terraform-pr.yml`) has not been run on a real pull request.
- The `lab` environment still needs the required-reviewer rule set in GitHub (the README says it should have one).

## Local alternative (no CI)
```bash
cd eks && cp backend.hcl.example backend.hcl   # edit bucket
terraform init -backend-config=backend.hcl
terraform apply -var='admin_principal_arns=["arn:aws:iam::575936991244:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AdministratorAccess_0e83b6a6d8405056"]'
```
