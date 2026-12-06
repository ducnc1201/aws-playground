# aws-playground

A cheap AWS learning playground. Each lab lives in its own directory under `labs/` and has its own README,
plan, Terraform stacks and code.

## Labs

| Lab | What it is | Cost |
|---|---|---|
| [labs/eks-oidc](labs/eks-oidc/README.md) | EKS + Terraform + GitHub Actions with keyless OIDC auth, plus a demo app that calls AWS through Pod Identity | about $0.10/mo permanent, about $0.14/hr while the cluster is up |

## Repo layout

```
labs/<lab>/           everything for one lab: README.md, PLAN.md, Terraform stacks, app, manifests
.github/workflows/    CI for all labs. GitHub only reads workflows here, so each one points into its lab
.tflint.hcl           shared tflint config
CLAUDE.md             project rules for Claude Code
```

Conventions for a new lab:
- Create `labs/<name>/` with its own `README.md` (setup, use, tear down, lessons learned).
- Keep state keys unique per lab in the shared state bucket if labs share one.
- Prefix new workflow files with the lab name (for example `<name>-apply.yml`) and limit their `paths:` and
  `working-directory:` to `labs/<name>/`.
- Cost matters: tear down what you create, and say in the lab README how.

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
Never create workload resources in the management account, and do not use its root login for lab work.
