# AWS Playground: EKS + Terraform + GitHub Actions OIDC

Goal: learn EKS, Terraform, GitHub Actions, and keyless CI auth (the AWS equivalent of GCP Workload Identity Federation), at the lowest possible cost.

## 1. Core idea: two Terraform stacks

The single biggest cost lever is **splitting persistent from ephemeral**. The EKS control plane alone is ~$73/month if left on, so the cluster only exists while you are studying.

| Stack | Lifetime | What's in it | Cost |
|---|---|---|---|
| `bootstrap/` | Permanent, applied once by hand | S3 state bucket, GitHub OIDC provider, IAM roles for CI, ECR repo, AWS Budget | ~$0.10/mo |
| `eks/` | Ephemeral, applied/destroyed by CI | VPC, EKS cluster, spot node group, access entries, demo workloads | ~$0.14 per hour it is up |

## 2. GCP Workload Identity Federation → AWS mapping

| GCP | AWS |
|---|---|
| Workload Identity Pool + Provider | IAM OIDC identity provider (`token.actions.githubusercontent.com`) |
| Attribute mapping / condition (`assertion.repository == ...`) | IAM role **trust policy** conditions on `sub` / `aud` / `repository` claims |
| Service account + `roles/iam.workloadIdentityUser` binding | IAM role + `sts:AssumeRoleWithWebIdentity` |
| `google-github-actions/auth` | `aws-actions/configure-aws-credentials` (`role-to-assume`, no secrets) |
| GKE Workload Identity (pod → GCP SA) | EKS **Pod Identity** (newer) or **IRSA** (pod → IAM role) |
| GKE IAM → RBAC | EKS **access entries** (replaces the old `aws-auth` ConfigMap) |

Two different "WIF" problems show up in this lab: **CI → AWS** (GitHub OIDC) and **pod → AWS** (Pod Identity/IRSA). Both are covered.

## 3. Architecture and cost decisions

- **Region `us-east-1`**: generally the cheapest.
- **Latest Kubernetes version**: standard support is $0.10/hr; extended support is $0.60/hr (6x). Never stay on an old version.
- **Public subnets only, no NAT Gateway**: a NAT Gateway is ~$0.045/hr (~$33/mo) plus per-GB. Nodes get public IPs ($0.005/hr each) and security groups block inbound. Fine for a lab, not for production.
- **Managed node group, Spot, 2x `t3.medium`** (x86, avoids multi-arch image builds). Spot is ~60-70% cheaper. `t3.small` caps at 11 pods and is too tight with system pods.
- **No ALB by default**: use `kubectl port-forward` or a NodePort. An ALB is added as an optional phase (~$0.04/hr while up).
- **No customer KMS key** (~$1/mo each), **no VPC interface endpoints** (~$0.01/hr per AZ each), **no Route 53 zone** ($0.50/mo).
- **Control plane logging off** (CloudWatch ingest costs). Turn on briefly if you want to study it.
- **Terraform state in S3 with native locking** (`use_lockfile = true`, Terraform >= 1.10), so no DynamoDB table is needed.
- **Public EKS API endpoint**, IAM-authenticated. GitHub-hosted runners cannot reach a private endpoint, and a private one would need a self-hosted runner or a VPN.
- **CI on GitHub-hosted runners**: free for public repos; private repos get 2,000 free min/mo. This lab uses roughly 200-400 min/mo.

## 4. Cost estimate (us-east-1, on-demand list prices from memory; Spot is variable)

Per hour while the cluster is up:

| Item | $/hr |
|---|---|
| EKS control plane (standard support) | 0.100 |
| 2x t3.medium Spot (~$0.0125 each, est.) | 0.025 |
| 2x public IPv4 on nodes | 0.010 |
| 2x 20 GB gp3 EBS (~$0.08/GB-mo) | 0.004 |
| **Total** | **~0.14** |

Optional add-ons while up: ALB ~+$0.04/hr (including its 2 public IPs), NAT Gateway +$0.045/hr.

Persistent stack: S3 state (pennies), ECR under 1 GB (~$0.10/mo), IAM/OIDC/Budgets (free; first 2 budgets are free) → **~$0.10/mo**.

| Scenario | Hours up | Monthly cost |
|---|---|---|
| Light (a few evenings) | 10 h | **~$1.50** |
| Typical (recommended pace) | 25 h | **~$3.60** |
| Heavy (+ ALB for 20 h, ArgoCD etc.) | 60 h | **~$9** |
| Forgot to destroy (730 h) | 730 h | **~$100** |
| Forgot to destroy + NAT Gateway | 730 h | **~$135** |

The whole lab, done over ~4 weeks of evenings, should land at about **$5-10 total**.

### Free-credit note
New AWS accounts can get up to $200 in credits under the Free plan (6 months or until credits run out). If this is a fresh account, the lab may cost $0 out of pocket. EKS is **not** an always-free service, and I have not confirmed that every EKS line item is credit-eligible, so keep the budget alarm on anyway. Accounts that have ever existed before are not eligible.

### Things to verify before starting
- Current Spot price for `t3.medium` (EC2 console → Spot Requests → Pricing history). It varies by AZ.
- Confirm numbers in the [AWS Pricing Calculator](https://calculator.aws/). I verified the EKS $0.10/$0.60 rates and the $0.005/hr public IPv4 charge against AWS pages; the NAT Gateway, EBS, ALB and instance prices above are from memory/third-party sources.

## 5. Guardrails (do these before anything else)

1. Enable MFA on root, then stop using root. Done: AWS Organizations with a separate member account (`aws-playground-lab`) for all lab resources; the management account only holds billing, Organizations and IAM Identity Center. Local Terraform uses an Identity Center user (`AdministratorAccess` on the member account, profile `aws-playground`). Budget alerts and the free-tier credit check should be done in the management account's Billing console.
2. AWS Budget: $10/month with alerts at 50% / 80% / 100% (actual) and 100% (forecast) to your email.
3. Billing → turn on Cost Explorer and Cost Anomaly Detection (free).
4. Tag everything via `default_tags` (`project=aws-playground`) so Cost Explorer can group it.
5. **Scheduled safety-net destroy**: a GitHub Actions cron (nightly) runs `terraform destroy` on `eks/` if it exists. This is the single best defense against the $100 mistake.
6. Before every destroy, delete Kubernetes `Service type=LoadBalancer` and Ingress objects first. Otherwise AWS-created ELBs/ENIs block VPC deletion and keep billing.
7. After a destroy, spot-check the console: EC2 instances, volumes, load balancers, NAT gateways, Elastic IPs, EKS clusters.

## 6. Phases

Each phase ends with something working plus a "break it on purpose" exercise.

### Phase 0: Account and tooling (no cost)
- Guardrails above. Install `terraform` (>= 1.10), `aws` CLI v2, `kubectl`, `helm`, `gh`.
- Create the GitHub repo (public is simplest: free Actions minutes; no secrets live in it anyway).

### Phase 1: Bootstrap stack (permanent)
- S3 bucket (versioned, encrypted, public access blocked) for state. Applied with local state first, then migrate to S3.
- ECR repo with lifecycle policy (keep last 5 images).
- AWS Budget.
- Learn: backends, `terraform init -migrate-state`, state locking.

### Phase 2: GitHub OIDC to AWS (the WIF piece)
- `aws_iam_openid_connect_provider` for `https://token.actions.githubusercontent.com`, audience `sts.amazonaws.com`.
- Three roles with distinct trust policies:
  - `gha-plan`: read-only; trusts `repo:OWNER/REPO:pull_request`.
  - `gha-apply`: admin-ish (scoped to what `eks/` needs); trusts only `repo:OWNER/REPO:environment:lab` (GitHub Environment with required reviewer).
  - `gha-ecr-push`: ECR push only; trusts `repo:OWNER/REPO:ref:refs/heads/main`.
- Minimal workflow: `permissions: id-token: write`, `configure-aws-credentials`, `aws sts get-caller-identity`.
- Break it on purpose: run from another branch/fork/environment and read the `AccessDenied` / `Not authorized to perform sts:AssumeRoleWithWebIdentity`. Decode the JWT and see the `sub` claim. Try a wildcard `sub` and understand why that is dangerous.

### Phase 3: Terraform in CI
- PR: `fmt -check`, `validate`, `tflint`, `trivy config` (or `checkov`), `plan` posted as a PR comment.
- Merge to main → `apply` job gated by the `lab` environment approval.
- `workflow_dispatch` with an input `action: apply | destroy`.
- Stretch: Infracost on PRs (free tier) to see cost diffs.

### Phase 4: EKS cluster (`eks/` stack)
- VPC: 2 AZs, public subnets only, subnet tags for ELB discovery.
- EKS via `terraform-aws-modules/eks/aws` (learn it) or raw resources (learn more; recommended for a second pass).
- Managed node group: Spot, `t3.medium`, min 1 / desired 2 / max 2.
- Add-ons: `vpc-cni`, `coredns`, `kube-proxy`, `eks-pod-identity-agent`.
- Access entries: your admin user + `gha-apply` role (`AmazonEKSClusterAdminPolicy`) + a namespaced-view-only entry for practice.
- Learn: control plane vs data plane, access entries vs `aws-auth`, `aws eks update-kubeconfig`.

### Phase 5: App deploy from CI
- Tiny HTTP app + Dockerfile in `app/`.
- Workflow: build → push to ECR (via `gha-ecr-push`) → deploy to EKS (`kubectl apply` or `helm upgrade --install`, via a role mapped through access entries).
- Learn: image tagging by git SHA, rollout status, `kubectl rollout undo`.

### Phase 6: Pod → AWS identity (the in-cluster WIF)
- Create an S3 bucket + IAM role, bind to a ServiceAccount using **Pod Identity**; then repeat with **IRSA** and compare (OIDC issuer per cluster vs the agent).
- Pod runs `aws s3 ls` with no static credentials. Break it by using the wrong ServiceAccount.

### Phase 7: Optional stretch (pick à la carte; each adds cost while up)
- AWS Load Balancer Controller + ALB Ingress (~$0.04/hr).
- Argo CD (GitOps) or Flux.
- Karpenter instead of managed node group.
- Kyverno/OPA policies, NetworkPolicy.
- Metrics (Prometheus on cluster; avoid managed CloudWatch Container Insights to dodge cost).
- Cluster version upgrade (1 minor version) to practice the upgrade path.

### Phase 8: Teardown drill
- Destroy via workflow, verify nothing is left, confirm bill shows ~$0 the next day.

## 7. Repo layout

Each lab lives in its own directory under `labs/`. Workflows must stay in `.github/workflows/` (a GitHub
requirement), so they sit at the repo root and point into the lab directory.

```
aws-playground/
├─ README.md                  # index of labs + shared account/profile setup
├─ CLAUDE.md
├─ .tflint.hcl                # shared lint config
├─ labs/
│  └─ eks-oidc/               # this lab
│     ├─ README.md  PLAN.md
│     ├─ bootstrap/           # permanent: state bucket, OIDC provider, IAM roles, ECR, budget
│     ├─ eks/                 # ephemeral: VPC, EKS, node group, access entries
│     ├─ k8s/                 # manifests / helm values for the demo app
│     └─ app/                 # tiny demo service + Dockerfile
└─ .github/workflows/
   ├─ terraform-pr.yml        # fmt/validate/lint/scan/plan on PR
   ├─ terraform-apply.yml     # apply/destroy, environment-gated, workflow_dispatch
   ├─ deploy-app.yml          # build, push to ECR, deploy to EKS
   └─ nightly-destroy.yml     # cron safety net
```

The state keys (`bootstrap/terraform.tfstate`, `eks/terraform.tfstate`) are object names in the state bucket,
not directory paths, so moving the lab did not change them.

## 8. Open decisions

1. **Public or private GitHub repo?** Public = free minutes and simplest. Private = 2,000 free min/mo, still enough.
2. **Local admin identity**: IAM Identity Center (better practice, a bit more setup) vs a plain IAM user (faster).
3. **Terraform module vs raw resources** for EKS in the first pass.
4. **New account?** If yes, the Free plan credits may cover everything.

## Sources
- [Amazon EKS pricing](https://aws.amazon.com/eks/pricing/)
- [EKS extended support pricing](https://aws.amazon.com/blogs/containers/amazon-eks-extended-support-for-kubernetes-versions-pricing)
- [AWS public IPv4 charge](https://aws.amazon.com/blogs/aws/new-aws-public-ipv4-address-charge-public-ip-insights)
- [AWS Free Tier credits](https://aws.amazon.com/blogs/aws/aws-free-tier-update-new-customers-can-get-started-and-explore-aws-with-up-to-200-in-credits)
