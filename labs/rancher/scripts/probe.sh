#!/usr/bin/env bash
# Run this in a second terminal during an upgrade. It calls the demo app on both nodes and Rancher itself about
# twice a second, prints every change, and sums up the outages when you press Ctrl-C.
#   bash scripts/probe.sh [seconds]
source "$(dirname "$0")/common.sh"

# The loop runs on the management node, next to the clusters, so a hiccup in your own connection is not counted.
# AWS ends a tunnel after an hour, so it stops and prints the summary before that.
read -r -d '' LOOP <<'REMOTE' || true
declare -A OK BAD STATE URL=([app-via-server]="http://$1:30080" [app-via-worker]="http://$2:30080" [rancher]="$3/ping")
STOP=0; trap "STOP=1" INT TERM
while [ $STOP = 0 ] && [ $SECONDS -lt "$4" ]; do
  for t in "${!URL[@]}"; do
    if curl -sfk --max-time 2 -o /dev/null "${URL[$t]}"; then s=up; else s=DOWN; fi
    [ $STOP = 0 ] || break
    if [ $s = up ]; then OK[$t]=$((${OK[$t]:-0} + 1)); else BAD[$t]=$((${BAD[$t]:-0} + 1)); fi
    if [ "${STATE[$t]:-}" != $s ]; then printf "%s  %-15s %s\n" "$(date +%T)" "$t" $s; STATE[$t]=$s; fi
  done
  sleep 0.3 || true
done
echo; echo "Requests that failed:"
for t in "${!URL[@]}"; do printf "  %-15s %s of %s\n" "$t" "${BAD[$t]:-0}" "$((${OK[$t]:-0} + ${BAD[$t]:-0}))"; done | sort
REMOTE

ARGS="$(output '[.private_ips.value.server, .private_ips.value.worker, .rancher_url.value] | join(" ")')"
echo "Probing. Press Ctrl-C for the summary."
# -t: gives the loop a terminal, so that Ctrl-C reaches it. $ARGS is three words on purpose.
exec ssh -t -F "$LAB/ssh_config" management "bash -c $(printf %q "$LOOP") probe $ARGS ${1:-3300}"
