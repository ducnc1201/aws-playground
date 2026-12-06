# aws-playground

Cheap EKS + Terraform + GitHub Actions (OIDC) lab. Design and cost model: [PLAN.md](PLAN.md).

```
bootstrap/   permanent (~$0.10/mo): state bucket, GitHub OIDC provider, CI roles, ECR, budget
eks/         ephemeral (~$0.14/hr):  VPC, EKS, Spot nodes, access entries, optional Pod Identity demo
app/         demo HTTP service + Dockerfile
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
Pod Identity demo: set `ENABLE_POD_IDENTITY_DEMO=true`, re-apply, then
`kubectl -n demo set env deploy/hello S3_BUCKET=aws-playground-lab-podid-<ACCOUNT_ID>` and `curl localhost:8080/s3`.

## 4. Tear down (always)
Actions > terraform-apply > `destroy`. The nightly job is only a backstop.
Then check the console for leftover EC2 instances, volumes, load balancers, NAT gateways, Elastic IPs.

## Local alternative (no CI)
```bash
cd eks && cp backend.hcl.example backend.hcl   # edit bucket
terraform init -backend-config=backend.hcl
terraform apply -var='admin_principal_arns=["arn:aws:iam::575936991244:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AdministratorAccess_0e83b6a6d8405056"]'
```
