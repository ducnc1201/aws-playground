# rancher: install Rancher, build a cluster with it, upgrade Kubernetes on both

You will:

1. Install **Rancher** on a one-node RKE2 cluster (the *management* cluster).
2. Have Rancher build a second, two-node RKE2 cluster (the *downstream* cluster).
3. Upgrade Kubernetes on **both**, while an app keeps running and a probe counts failed requests.
4. Optional: upgrade Rancher itself to unlock a newer Kubernetes, then upgrade again. Practise a rollback.

> Status: tested against simulated nodes (full run, second run, refused version jump, bad join token, interrupted
> upgrade), not yet on real ones.

## Cost

About **$0.11 per hour** on Spot, so a three-hour session is about $0.33. On-demand is about $0.22 per hour.

| Piece | Spot, us-east-1 | On-demand |
|---|---|---|
| Management node, `m6a.large` (2 vCPU, 8 GB) | $0.036/hr | $0.086/hr |
| Downstream server, `t3a.large` (2 vCPU, 8 GB) | $0.032/hr | $0.075/hr |
| Downstream worker, `t3a.medium` (2 vCPU, 4 GB) | $0.016/hr | $0.038/hr |
| Three public IPv4 addresses | $0.015/hr | same |
| 70 GB of gp3 disk | about $0.008/hr | same |

Prices from the AWS price pages on 2026-12-22; Spot moves. T3a nodes can add a few cents of CPU credits.

Left out to save money: EKS ($0.10/hr per cluster), a NAT gateway, a load balancer and a DNS zone.
`rancher.<ip>.sslip.io` stands in for the DNS name.

**Safety net:** every instance terminates itself 6 hours after boot (`auto_terminate_minutes`). You still need
to run `down.sh`; the timer is for the evening you forget.

## Why RKE2

RKE2 is the distribution Rancher users mostly run in production: hardened towards the CIS benchmark, etcd by default,
control plane as static pods. K3s, its small sibling, packs everything into one process for edge and small clusters.
Rancher handles both the same way.

| | RKE2 | K3s |
|---|---|---|
| Minimum server node | 4 GB (8 GB recommended) | 2 GB |
| Datastore by default | etcd | SQLite |
| Upgrading by hand | run the installer, **then restart the service** | run the installer (it restarts K3s) |
| `kubectl` and kubeconfig | under `/var/lib/rancher/rke2/bin`, `/etc/rancher/rke2` | on the PATH, `/etc/rancher/k3s` |

## How it fits together

```mermaid
flowchart LR
    you([Your terminal and browser]) -- "AWS sign-in,<br/>any network" --> E[Instance Connect<br/>Endpoint]
    E -- "SSH" --> vpc
    subgraph vpc [One public subnet]
        subgraph mgmt ["Management cluster (1 node)"]
            R["Rancher 2.15<br/>on RKE2"]
        end
        subgraph down ["Downstream cluster (2 nodes)"]
            S["server<br/>etcd, control plane, worker"]
            W["worker"]
        end
        S -- "agents dial out<br/>to 443" --> R
        W -- "agents dial out<br/>to 443" --> R
    end
```

The agents always connect *to* Rancher; Rancher never opens a connection to a node. That is why Rancher can manage
clusters behind a firewall, and why your apps keep running when Rancher is down (you will see that in step 3).

Who upgrades what:

| Upgrade | Who does it | How |
|---|---|---|
| Kubernetes on the management cluster | you | run the RKE2 installer with a new version, restart the service |
| Kubernetes on the downstream cluster | Rancher | change `kubernetesVersion` (UI or `kubectl`) |
| Rancher itself | you | `helm upgrade` |

## Before you start

From WSL. You need `terraform`, the AWS CLI, `jq`, `ssh` and Ansible. Helm and kubectl run on the nodes.

```bash
uv tool install ansible-core                           # once (or: sudo apt install ansible-core)
aws sso login --profile aws-playground
export AWS_PROFILE=aws-playground
ssh-keygen -t ed25519 -N '' -f ~/.ssh/rancher-lab      # once
cd labs/rancher/infra
terraform init
terraform apply
cd ..                                                  # everything below runs from labs/rancher
export ANSIBLE_INVENTORY=$PWD/ansible/inventory.yml
ansible all -m ping                                    # three times "pong" means you are ready
```

`terraform apply` writes `ansible/inventory.yml` and `ssh_config` for the new nodes. In a second terminal, set both `export`
lines again.

### How you reach the nodes

Through an **EC2 Instance Connect Endpoint** (`infra/access.tf`), from any network: home, tethering, a cafe. SSH travels
inside an HTTPS connection to AWS, AWS checks your IAM login, and the endpoint connects to the node from inside the VPC.
No port is open to the internet, and your address does not matter. The endpoint is free.

- **Terminal:** nothing to do. Ansible and the scripts use the generated `ssh_config`, which starts the tunnel.
- **Browser:** leave `bash scripts/proxy.sh` running in its own terminal. It opens a separate browser
  window that uses the proxy. Your normal browser windows cannot reach the lab.

One connection lasts an hour at most (an AWS limit). `proxy.sh` reconnects by itself, and `probe.sh` stops after 55
minutes. For something other than SSH, or longer sessions, the usual alternative is Session Manager. It needs an IAM
role on each node and a plugin on your machine.

### SSH and post-quantum

Ed25519 is not broken. A large enough quantum computer would break it, along with RSA and ECDSA, but none exists yet.
SSH has two parts, with different urgency:

| Part | Risk today | This lab |
|---|---|---|
| **Key exchange** (encrypts the session) | Traffic recorded now could be decrypted later | Post-quantum only (ML-KEM or sntrup761, each combined with X25519). SSH refuses anything else |
| **Login key** (proves who you are) | None yet: a recorded login cannot be forged afterwards | Ed25519, used for a few hours |

The post-quantum login key is `ssh-mldsa44-ed25519`. It is on by default from OpenSSH 10.6 (October 2026), and Ubuntu
24.04 ships 9.6. EC2 key pairs only accept RSA and Ed25519. Source: <https://www.openssh.com/pq.html>.

### How the playbooks work

| Where | What |
|---|---|
| `ansible/01-...yml` to `05-...yml` | One playbook per step below |
| `ansible/group_vars/all.yml` | Every version the lab uses |
| `ansible/tasks/` | Shared steps: install RKE2, install Rancher, wait, check an upgrade |
| `scripts/` | Small helpers for looking around: `status`, `k` (kubectl), `ssh`, `password`, `proxy`, `probe`, `down` |

You can run any playbook again: finished work is skipped (`changed=0`) and nothing is ever downgraded. An upgrade
that skips a minor version is refused. Ansible only drives the management side of the downstream upgrade: it
changes the version in Rancher, and Rancher upgrades the nodes.

## 1. Install Rancher

```bash
ansible-playbook ansible/01-install-rancher.yml
```

It installs RKE2, then cert-manager (which issues Rancher's certificate), then the Rancher Helm chart. Read the
playbook: it is short, and the commands are the ones you would type.

Open Rancher through the proxy (`bash scripts/proxy.sh` in a second terminal) and accept the self-signed certificate.
Get the first-login password with the command below; Rancher then asks you to choose your own (12 characters or more).

```bash
bash scripts/password.sh
```

## 2. Build the downstream cluster

```bash
ansible-playbook ansible/02-create-cluster.yml
```

The playbook creates a `Cluster` object (`ansible/templates/cluster.yaml.j2`) and runs Rancher's registration command
on both nodes. To do it by hand instead: **Cluster Management > Create > Custom**, choose a **v1.35** RKE2 version, name
it `demo`, then copy the registration command to each node (`bash scripts/ssh.sh server`). Tick all three roles for
`server` and only *Worker* for `worker`. Then run the playbook anyway: it skips what exists and deploys the demo app.

Look around afterwards:

```bash
bash scripts/status.sh
bash scripts/k.sh downstream get pods -A
bash scripts/k.sh management get clusters.provisioning.cattle.io -A
```

## 3. Upgrade the management cluster

Start the probe in a **second terminal** and leave it running for steps 3 and 4:

```bash
bash scripts/probe.sh
```

Then:

```bash
ansible-playbook ansible/03-upgrade-management.yml      # v1.35.9 -> v1.36.5
```

It takes an etcd snapshot, runs the installer for the new version and restarts `rke2-server`. Watch the probe: does Rancher go down?
Does the app?

<details><summary>What to expect</summary>

There is one management node, so Rancher can be unreachable for a while. The app on the downstream cluster does not
notice: Rancher manages clusters, it is not in the path of their traffic. In production you run three management
nodes and upgrade them one at a time.
</details>

## 4. Upgrade the downstream cluster

```bash
ansible-playbook ansible/04-upgrade-downstream.yml      # v1.35.9 -> v1.36.5
```

In the UI: **Cluster Management > demo > ⋮ > Edit Config > Kubernetes Version > Save**. Take a snapshot first
(⋮ > **Take Snapshot**).

Rancher upgrades `server` first, then `worker`. Each node is cordoned, drained, upgraded and uncordoned. Follow it
with:

```bash
bash scripts/k.sh downstream get nodes -w
bash scripts/k.sh downstream get pods -l app=demo -o wide
```

Stop the probe with Ctrl-C and read the summary. Then find out what each safeguard does: remove one from
`manifests/demo-app.yaml` (the PodDisruptionBudget, the second replica, or the `preStop` sleep), apply it, and watch
what a `kubectl drain` does to the probe.

## 5. Optional: upgrade Rancher, then go to 1.37

Rancher 2.15 does not offer Kubernetes 1.37, so Rancher goes first:

```bash
ansible-playbook ansible/05-upgrade-rancher.yml           # 2.15.3 -> 2.16.0
ansible-playbook ansible/03-upgrade-management.yml -e k8s_target=v1.37.2+rke2r1
ansible-playbook ansible/04-upgrade-downstream.yml -e k8s_target=v1.37.2+rke2r1
```

## 6. Optional: roll back

Kubernetes has no downgrade. Going back means restoring the etcd snapshot you took before the upgrade, together with
the old version: **demo > Snapshots > ⋮ > Restore**, and choose to restore the Kubernetes version as well. Anything
created after the snapshot is lost. Create a ConfigMap after the upgrade and check that it is gone after the restore.

## Tear down

```bash
bash scripts/down.sh
```

It runs `terraform destroy`, then asks AWS directly whether any instance, disk or VPC of the lab is left.

## Rules to remember

- **Order:** Rancher first (if it needs to support the new version), then the management cluster, then downstream.
- **One minor version at a time.** 1.35 to 1.36 to 1.37, never 1.35 to 1.37.
- **Control plane before workers.** A kubelet may be older than the API server, never newer.
- **Check the support matrix**, not only what the chart accepts:
  <https://www.suse.com/suse-rancher/support-matrix/all-supported-versions/>
- **Snapshot before every upgrade**, and copy it off the node in production. Here it stays on the node's disk.
- **Draining is off by default in Rancher.** Without it, pods keep running while RKE2 restarts. With it, pods move,
  which is safer for the node and harder on badly configured apps. This lab turns it on.
- **Read the release notes for changed defaults.** A real one on this path: ingress-nginx was retired in March 2026, so
  RKE2 makes Traefik the default in 1.36 and drops ingress-nginx for new clusters in 1.37. An old cluster has to
  migrate its Ingresses first ([guide](https://docs.rke2.io/reference/ingress_migration)). This lab names Traefik in
  the RKE2 config from the start.
- **Look for removed APIs** before a minor upgrade. They break workloads more often than the upgrade itself.

## Troubleshooting

| Symptom | Look at |
|---|---|
| SSH fails on every node | Your AWS sign-in expired: `aws sso login --profile aws-playground` |
| The browser cannot open Rancher | `proxy.sh` is not running, or the page is open in a window that does not use the proxy |
| `terraform apply` says there is no Spot capacity | Another `availability_zone`, or `-var use_spot=false` |
| `MaxSpotInstanceCountExceeded` | The account's Spot quota (8 vCPUs here; the lab uses 6). Terminated instances keep counting for a minute or two, so replacing all three at once can hit it. Wait two minutes and `terraform apply` again |
| `no hosts matched` | `ANSIBLE_INVENTORY` is not set in this terminal, or `terraform apply` has not run |
| An instance disappeared | Spot took it back, or the 6-hour timer fired. `down.sh`, then start again |
| Registration fails with `401 received while downloading Rancher connection information` | The join token is wrong or expired. A command read with `kubectl` contains the placeholder `{token}`; the real token is in the secret named by `tokenSecretName` |
| Pods stay `Pending` with `Insufficient cpu` | RKE2 reserves much of a 2 vCPU node for the control plane. Destroy, then apply with `-var management_instance_type=m6a.xlarge` (about $0.04/hr more; uses the whole Spot quota) |
| RKE2 does not start | `bash scripts/ssh.sh management`, then `sudo journalctl -u rke2-server -f` |
| Node never joins | `bash scripts/ssh.sh worker`, then `sudo journalctl -u rancher-system-agent -f` |
| Cluster stuck in *Updating* | **Conditions** and **Provisioning Log** on the cluster page; often a drain blocked by a PodDisruptionBudget |
| Rancher will not start | `bash scripts/k.sh management -n cattle-system logs deploy/rancher --tail=50` |

## Not like production

One management node instead of three, less memory than Rancher recommends, a self-signed certificate, nodes with public
addresses (cheaper than a NAT gateway, and nothing can connect in), and snapshots kept on the node. For smaller nodes, the downstream cluster could be K3s: Rancher only needs a `+k3s1` version
in `kubernetesVersion`, but the helpers here expect RKE2's paths.
