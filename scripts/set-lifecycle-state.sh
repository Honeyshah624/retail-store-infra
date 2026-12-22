#!/usr/bin/env bash
# Purpose: Record the environment lifecycle state in the SSM parameter created
# by the persistent Terraform root (/<project>-<environment>/lifecycle/state).
# Called by: infrastructure-create.yml (ARC_READY) and
# infrastructure-destroy.yml (DESTROYING, OFFLINE).
set -euo pipefail

config_file="${1:?config file is required}"
state="${2:?state is required}"

case "$state" in
  ARC_READY|DESTROYING|OFFLINE) ;;
  *) echo "Unsupported lifecycle state: $state" >&2; exit 2 ;;
esac

project="$(yq -r '.project_name' "$config_file")"
environment="$(yq -r '.environment' "$config_file")"
parameter="/${project}-${environment}/lifecycle/state"

aws ssm put-parameter \
  --name "$parameter" \
  --value "$state" \
  --type String \
  --overwrite \
  >/dev/null

echo "Lifecycle state $parameter = $state"
