#!/usr/bin/env bash
# Shell on a node:   bash scripts/ssh.sh management|server|worker
source "$(dirname "$0")/common.sh"
case "${1:-}" in
  management | server | worker) exec ssh -F "$LAB/ssh_config" "$1" ;;
  *) echo "Usage: ssh.sh management|server|worker" >&2; exit 2 ;;
esac
