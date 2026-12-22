#!/usr/bin/env bash
# Purpose: Fail fast when an environment configuration is incomplete or unsafe.
# Called by: infrastructure create/destroy and reusable Terraform workflows
# before Terraform execution.
# Checks required fields, schema, ARC scaling, endpoint CIDRs, availability zones,
# subnet counts, and existing-VPC requirements.
set -euo pipefail

config_file="${1:-config/dev.yaml}"
command -v yq >/dev/null || { echo "yq v4 is required" >&2; exit 1; }
[[ -f "$config_file" ]] || { echo "Configuration not found: $config_file" >&2; exit 1; }

required=(
  '.schema_version' '.project_name' '.environment' '.aws.region'
  '.terraform.persistent_state_key' '.terraform.ephemeral_state_key'
  '.eks.cluster_name' '.eks.kubernetes_version' '.network.create_vpc'
  '.application.repository' '.application.branch' '.application.namespace'
  '.arc.runner_scale_set_name' '.arc.controller_namespace' '.arc.runner_namespace'
  '.arc.controller_chart_version' '.arc.runner_chart_version'
)
for path in "${required[@]}"; do
  value="$(yq -r "$path // \"\"" "$config_file")"
  [[ -n "$value" && "$value" != "null" ]] || { echo "Missing required configuration: $path" >&2; exit 1; }
done

[[ "$(yq -r '.schema_version' "$config_file")" == "1" ]] || { echo "Unsupported schema_version" >&2; exit 1; }
[[ "$(yq -r '.arc.min_runners' "$config_file")" =~ ^[0-9]+$ ]] || { echo "arc.min_runners must be an integer" >&2; exit 1; }
[[ "$(yq -r '.arc.max_runners' "$config_file")" =~ ^[1-9][0-9]*$ ]] || { echo "arc.max_runners must be positive" >&2; exit 1; }
(( $(yq -r '.arc.min_runners' "$config_file") <= $(yq -r '.arc.max_runners' "$config_file") )) || { echo "min_runners must not exceed max_runners" >&2; exit 1; }

while IFS= read -r cidr; do
  [[ "$cidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || {
    echo "Invalid IPv4 CIDR in eks.public_access_cidrs: $cidr" >&2
    exit 1
  }
done < <(yq -r '.eks.public_access_cidrs[]?' "$config_file")

if [[ "$(yq -r '.network.create_vpc' "$config_file")" == "true" ]]; then
  az_count="$(yq -r '.network.availability_zones | length' "$config_file")"
  [[ "$az_count" -ge 2 ]] || { echo "At least two availability zones are required" >&2; exit 1; }
  [[ "$(yq -r '.network.public_subnet_cidrs | length' "$config_file")" == "$az_count" ]] || { echo "Public subnet count must match AZ count" >&2; exit 1; }
  [[ "$(yq -r '.network.private_subnet_cidrs | length' "$config_file")" == "$az_count" ]] || { echo "Private subnet count must match AZ count" >&2; exit 1; }
else
  [[ "$(yq -r '.network.existing_vpc_id // ""' "$config_file")" != "" ]] || { echo "existing_vpc_id is required" >&2; exit 1; }
fi

echo "Configuration valid: $config_file"

