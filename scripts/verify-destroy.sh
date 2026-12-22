#!/usr/bin/env bash
# Purpose: Verify actual AWS cleanup after Terraform destroy before lifecycle
# state may be marked OFFLINE.
# Called by: .github/workflows/infrastructure-destroy.yml after Terraform
# destroy completes.
# Checks the EKS cluster and tagged ephemeral EC2 instances, EBS volumes, NAT
# gateways, Elastic IPs, and load balancers, retrying asynchronous AWS cleanup.
set -euo pipefail
config_file="${1:-config/dev.yaml}"
cluster="$(yq -r '.eks.cluster_name' "$config_file")"
project="$(yq -r '.project_name' "$config_file")"
environment="$(yq -r '.environment' "$config_file")"

if aws eks describe-cluster --name "$cluster" >/dev/null 2>&1; then echo "EKS cluster still exists: $cluster" >&2; exit 1; fi
filters=("Name=tag:Project,Values=$project" "Name=tag:Environment,Values=$environment" "Name=tag:Lifecycle,Values=ephemeral")
for _ in $(seq 1 30); do
  instances="$(aws ec2 describe-instances --filters "${filters[@]}" 'Name=instance-state-name,Values=pending,running,stopping,stopped' --query 'Reservations[].Instances[].InstanceId' --output text)"
  volumes="$(aws ec2 describe-volumes --filters "${filters[@]}" --query 'Volumes[].VolumeId' --output text)"
  nats="$(aws ec2 describe-nat-gateways --filter "${filters[@]}" 'Name=state,Values=pending,available,deleting' --query 'NatGateways[].NatGatewayId' --output text)"
  eips="$(aws ec2 describe-addresses --filters "${filters[@]}" --query 'Addresses[].AllocationId' --output text)"
  lbs="$(aws resourcegroupstaggingapi get-resources \
    --tag-filters "Key=Project,Values=$project" "Key=Environment,Values=$environment" "Key=Lifecycle,Values=ephemeral" \
    --resource-type-filters elasticloadbalancing:loadbalancer --query 'ResourceTagMappingList[].ResourceARN' --output text)"
  [[ -z "$instances$volumes$nats$eips$lbs" ]] && { echo "No owned ephemeral cluster, compute, volume, NAT, EIP, or load balancer remains"; exit 0; }
  echo "Waiting for AWS cleanup: instances=[$instances] volumes=[$volumes] nat=[$nats] eip=[$eips] lb=[$lbs]"
  sleep 20
done
echo "Owned ephemeral AWS resources remain after cleanup timeout" >&2
exit 1

