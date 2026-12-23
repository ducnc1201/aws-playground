# Shared helpers. Sourced by the other scripts, not run directly.
set -euo pipefail

LAB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export AWS_PROFILE="${AWS_PROFILE:-aws-playground}"
if [ ! -f "$LAB/ssh_config" ]; then
  echo "No ssh_config. Run terraform apply in labs/rancher/infra first." >&2
  exit 1
fi

# on <management|server|worker> <command...>   run a command on a node over SSH
on() {
  local node="$1"; shift
  ssh -F "$LAB/ssh_config" "$node" "$@"
}

# kubectl against each cluster. It runs on the node, so the API servers never face the internet.
KUBECTL="sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
km() { on management "$KUBECTL" "$(printf '%q ' "$@")"; }
kd() { on server "$KUBECTL" "$(printf '%q ' "$@")"; }

output() { terraform -chdir="$LAB/infra" output -json | jq -r "$1"; }
say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
