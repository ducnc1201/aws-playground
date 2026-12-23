#!/usr/bin/env bash
# What runs where, and at which version.
source "$(dirname "$0")/common.sh"
say "Rancher"
km -n cattle-system get deploy rancher -o 'jsonpath={.spec.template.spec.containers[0].image}{"\n"}'
say "Management cluster"
km get nodes
say "Downstream cluster, as Rancher sees it"
km -n fleet-default get clusters.provisioning.cattle.io 2>/dev/null || echo "none yet"
if on server sudo test -e /etc/rancher/rke2/rke2.yaml; then
  say "Downstream cluster, from its own API"
  kd get nodes
  kd get pods -l app=demo -o wide
fi
