#!/usr/bin/env bash
# Purpose: Verify that this repository contains only the infrastructure layer
# and that create/destroy preserve the required safety ordering.
set -euo pipefail

fail() { echo "Acceptance check failed: $*" >&2; exit 1; }

for tool in yq jq grep terraform; do
  command -v "$tool" >/dev/null || fail "$tool is required"
done

[[ -f .github/workflows/infrastructure-create.yml ]] || fail "infrastructure create workflow missing"
[[ -f .github/workflows/infrastructure-destroy.yml ]] || fail "infrastructure destroy workflow missing"
[[ -f .github/workflows/reusable-terraform.yml ]] || fail "reusable Terraform workflow missing"
[[ -f .github/workflows/reusable-arc.yml ]] || fail "reusable ARC workflow missing"

[[ ! -e .github/workflows/eks-lifecycle.yml ]] || fail "central lifecycle workflow must not remain in infra repo"
[[ ! -e .github/workflows/retail-application.yml ]] || fail "application workflow must not remain in infra repo"
[[ ! -e .github/workflows/arc-smoke.yml ]] || fail "ARC smoke workflow must live in app repo"

grep -Fq 'operation: apply' .github/workflows/infrastructure-create.yml || fail "Terraform apply call missing"
grep -Fq 'operation: install' .github/workflows/infrastructure-create.yml || fail "ARC install call missing"
grep -Fq 'needs: terraform_create' .github/workflows/infrastructure-create.yml || fail "ARC install is not ordered after Terraform apply"

grep -Fq 'operation: uninstall' .github/workflows/infrastructure-destroy.yml || fail "ARC uninstall call missing"
grep -Fq 'operation: destroy' .github/workflows/infrastructure-destroy.yml || fail "Terraform destroy call missing"
grep -Fq 'needs: arc_destroy' .github/workflows/infrastructure-destroy.yml || fail "Terraform destroy is not ordered after ARC uninstall"
grep -Fq 'needs: terraform_destroy' .github/workflows/infrastructure-destroy.yml || fail "cleanup verification is not ordered after Terraform destroy"
grep -Fq 'Verify ephemeral infrastructure cleanup' .github/workflows/infrastructure-destroy.yml || fail "post-destroy verification missing"

# GitHub expressions must be matched literally.
# shellcheck disable=SC2016
grep -Fq 'ARC_GITHUB_CONFIG_URL: ${{ vars.ARC_TARGET_REPOSITORY }}' .github/workflows/reusable-arc.yml || fail "ARC target application repository missing"
grep -Fq 'Application namespace' .github/workflows/reusable-arc.yml || fail "application removal safety check missing"
grep -Fq 'Detect current GitHub runner public CIDR' .github/workflows/reusable-terraform.yml || fail "GitHub runner CIDR detection missing"
if grep -R -n -E 'runner_public_cidr:[[:space:]]*""' .github/workflows; then
  fail "empty runner CIDR input remains"
fi

if grep -n -E 'arc-smoke\.yml|retail-application\.yml|GH_REPOSITORY|GH_TOKEN' scripts/drain-runners.sh; then
  fail "single-repository workflow cancellation remains in runner drain"
fi
grep -Fq 'central orchestrator' scripts/drain-runners.sh || fail "safe runner drain timeout guidance missing"

grep -Fq 'use_lockfile=true' .github/workflows/reusable-terraform.yml || fail "native S3 lockfile missing"
grep -Fq 'bootstrap_self_managed_addons = false' terraform/modules/eks/main.tf || fail "EKS Auto Mode addon setting missing"
grep -Fq 'compute_config' terraform/modules/eks/main.tf || fail "Auto Mode compute missing"
grep -Fq 'block_storage' terraform/modules/eks/main.tf || fail "Auto Mode storage missing"
grep -Fq 'elastic_load_balancing' terraform/modules/eks/main.tf || fail "Auto Mode load balancing missing"
grep -Fq 'min_runners: 0' config/dev.yaml || fail "zero-idle ARC setting missing"

if grep -R -n -E \
  --exclude=static-acceptance.sh \
  --exclude-dir=.git \
  --exclude-dir=.terraform \
  'id-token:|role-to-assume:|aws_iam_openid_connect_provider' .; then
  fail "OIDC configuration is forbidden"
fi
if grep -R -n -E \
  --exclude-dir=.git \
  --exclude-dir=.terraform \
  'AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|BEGIN (RSA )?PRIVATE KEY' .; then
  fail "credential-like material found"
fi

acceptance_tmp="$(mktemp -d)"
trap 'rm -rf "$acceptance_tmp"' EXIT

AWS_ACCOUNT_ID=123456789012 TF_STATE_BUCKET=acceptance-state-bucket \
  scripts/generate-tfvars.sh config/dev.yaml persistent "$acceptance_tmp/persistent.json"

AWS_ACCOUNT_ID=123456789012 TF_STATE_BUCKET=acceptance-state-bucket \
  INFRA_AWS_PRINCIPAL_ARN=arn:aws:iam::123456789012:user/infra \
  APP_AWS_PRINCIPAL_ARN=arn:aws:iam::123456789012:user/app \
  RUNNER_PUBLIC_CIDR=203.0.113.10/32 \
  scripts/generate-tfvars.sh config/dev.yaml ephemeral "$acceptance_tmp/ephemeral.json"

jq -e '
  (.cluster_public_access_cidrs | length) == 4 and
  (.cluster_public_access_cidrs | index("182.76.141.104/29")) != null and
  (.cluster_public_access_cidrs | index("115.112.142.32/29")) != null and
  (.cluster_public_access_cidrs | index("14.97.73.248/29")) != null and
  (.cluster_public_access_cidrs | index("203.0.113.10/32")) != null and
  .eks_access_entries.application.namespaces == ["retail-store"]
' "$acceptance_tmp/ephemeral.json" >/dev/null || fail "generated ephemeral variables are invalid"

bash -n scripts/*.sh
terraform fmt -check -recursive
echo "Infrastructure static acceptance checks passed"
