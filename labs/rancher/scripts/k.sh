#!/usr/bin/env bash
# kubectl for either cluster:   bash scripts/k.sh management get pods -A
#                               bash scripts/k.sh downstream get nodes
source "$(dirname "$0")/common.sh"
case "${1:-}" in
  management) shift; km "$@" ;;
  downstream) shift; kd "$@" ;;
  *) echo "Usage: k.sh management|downstream <kubectl arguments>" >&2; exit 2 ;;
esac
