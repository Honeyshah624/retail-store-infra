#!/usr/bin/env bash
# Purpose: Stop ARC from accepting new work and safely drain active ephemeral
# runner pods before ARC or EKS is removed.
# Called by: .github/workflows/reusable-arc.yml during ARC uninstall.
# Steps: scale the runner set to zero and wait for active jobs to finish. The
# central orchestrator must stop application workflows before it calls the
# infrastructure destroy workflow. A timeout fails safely instead of deleting
# runner pods that may still be executing a job.
set -euo pipefail
config_file="${1:-config/dev.yaml}"
runner_ns="$(yq -r '.arc.runner_namespace' "$config_file")"
runner_name="$(yq -r '.arc.runner_scale_set_name' "$config_file")"
timeout="$(yq -r '.timeouts.drain_seconds' "$config_file")"

active_runners() {
  local runners_json
  runners_json="$(
    kubectl -n "$runner_ns" \
      get ephemeralrunners.actions.github.com \
      --output=json
  )"
  jq '[.items[] | select(.status.phase == "Running" or .status.phase == "Pending")] | length' \
    <<<"$runners_json"
}

helm upgrade "$runner_name" \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set \
  --namespace "$runner_ns" --version "$(yq -r '.arc.runner_chart_version' "$config_file")" \
  --reuse-values --set minRunners=0 --set maxRunners=0 --wait --timeout 10m

deadline="$(( $(date +%s) + timeout ))"
while (( $(date +%s) < deadline )); do
  active="$(active_runners)"
  [[ "$active" == "0" ]] && { echo "ARC runners drained"; exit 0; }
  echo "Waiting for $active active runner(s)"
  sleep 15
done

echo "ARC runners did not drain within ${timeout} seconds." >&2
echo "Stop application workflows through the central orchestrator, then retry infrastructure destroy." >&2
exit 1

