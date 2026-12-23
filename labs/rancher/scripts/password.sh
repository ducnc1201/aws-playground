#!/usr/bin/env bash
# Shows the first-login password that Rancher generated. The user name is admin.
source "$(dirname "$0")/common.sh"
km get secret -n cattle-system bootstrap-secret -o 'go-template={{.data.bootstrapPassword|base64decode}}{{"\n"}}'
