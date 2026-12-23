#!/usr/bin/env bash
# A SOCKS proxy into the lab, for your browser. Leave it running and stop it with Ctrl-C.
source "$(dirname "$0")/common.sh"
URL="$(output .rancher_url.value)"
# The proxy only works in a browser that is told to use it. This window gets its own profile, so your normal browsing
# does not go through the lab.
OPEN="\"--user-data-dir=\$env:TEMP\\rancher-lab --proxy-server=socks5://127.0.0.1:1080 $URL\""
cat <<MSG
Proxy on 127.0.0.1:1080. A separate browser window opens by itself; use only that one for the lab.
If it does not open, or you closed it, run this in a Windows PowerShell window (msedge works too):

  Start-Process chrome $OPEN

The demo app opens in the same window: http://$(output .private_ips.value.server):30080
MSG
open_browser() {
  for _ in $(seq 30); do
    if (exec 3<>/dev/tcp/127.0.0.1/1080) 2>/dev/null; then
      for browser in chrome msedge; do
        powershell.exe -NoProfile -Command "Start-Process $browser $OPEN -ErrorAction Stop" >/dev/null 2>&1 && return
      done
      return
    fi
    sleep 1
  done
}
if command -v powershell.exe >/dev/null; then open_browser & fi

trap 'exit 0' INT TERM
while :; do
  START=$SECONDS
  ssh -F "$LAB/ssh_config" -N -D 127.0.0.1:1080 -o ExitOnForwardFailure=yes management || true
  if ((SECONDS - START < 30)); then echo "The tunnel does not stay open. Signed in to AWS? Port 1080 free?" >&2; exit 1; fi
  echo "$(date +%T)  tunnel closed (AWS ends each one after an hour at most), opening a new one"
done
