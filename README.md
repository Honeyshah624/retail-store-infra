# Retail Store Infrastructure

This repository owns the AWS infrastructure layer for the retail-store
environment. It provisions the persistent Terraform resources, creates and
destroys the ephemeral EKS Auto Mode environment, and installs or removes
GitHub Actions Runner Controller (ARC).

It does not schedule the daily lifecycle or build/deploy the application.

## Three-repository architecture

| Repository | Responsibility |
|---|---|
| `retail-store-orchestrator` | Weekday schedule, cross-repository dispatch and result monitoring |
| `retail-store-infra` | Terraform, EKS Auto Mode, networking, ECR/IAM policy resources, ARC install/uninstall, destroy verification and the lifecycle state parameter (`ARC_READY`, `DESTROYING`, `OFFLINE`) |
| `retail-store-app` | Application test/build/push/deploy, smoke test and application undeploy |

Creation order:

```text
orchestrator -> infrastructure create -> Terraform apply -> ARC install
             -> state ARC_READY -> ARC smoke test -> application deploy
```

Destruction order:

```text
orchestrator -> application undeploy -> infrastructure destroy
             -> state DESTROYING -> verify application namespace empty
             -> drain/uninstall ARC -> Terraform destroy -> verify AWS cleanup
             -> state OFFLINE
             -> OFFLINE
```

## Repository map

| Path | Purpose |
|---|---|
| `terraform/bootstrap/backend` | One-time protected S3 Terraform backend creation |
| `terraform/environments/dev/persistent` | Persistent ECR, coordination resources, policies and optional shared networking |
| `terraform/environments/dev/ephemeral` | Daily EKS Auto Mode cluster and optional daily VPC |
| `terraform/modules` | Reusable Terraform modules |
| `config/dev.yaml` | Non-secret infrastructure and ARC configuration |
| `helm/arc` | ARC controller and runner scale-set Helm values |
| `scripts` | Terraform variable generation, ARC lifecycle and destroy verification |
| `.github/workflows/reusable-terraform.yml` | Reusable Terraform apply/destroy implementation |
| `.github/workflows/reusable-arc.yml` | Reusable ARC install/uninstall implementation |
| `.github/workflows/infrastructure-create.yml` | Child workflow called by the orchestrator for create |
| `.github/workflows/infrastructure-destroy.yml` | Child workflow called by the orchestrator for destroy |

## Create workflow

`infrastructure-create.yml` performs these operations in order:

1. Detect the current GitHub-hosted runner public `/32` CIDR.
2. Generate Terraform variables from `config/dev.yaml`.
3. Apply the ephemeral Terraform root.
4. Install the ARC controller and runner scale set with Helm.
5. Validate the ARC installation.

ARC is configured for the `retail-store-app` repository through the
`ARC_TARGET_REPOSITORY` GitHub Environment variable.

## Destroy workflow

The central orchestrator must complete application undeploy before it calls
`infrastructure-destroy.yml`. The infrastructure workflow then:

1. Refuses to continue while application workloads, services, ingresses, PVCs,
   or Helm releases remain in the configured namespace.
2. Deletes the namespace only after the application undeploy workflow has
   emptied it.
3. Scales the ARC runner set to zero and waits for active jobs to drain.
4. Uninstalls the ARC runner scale set and controller.
5. Runs Terraform destroy for the ephemeral root.
6. Verifies that owned EKS, EC2, EBS, NAT, EIP and load-balancer resources are gone.

Runner drain fails safely on timeout. It does not force-delete a runner that
may still be executing application work.

## Required GitHub Environment

Create a `dev` Environment in this repository.

Secrets:

```text
INFRA_AWS_ACCESS_KEY_ID
INFRA_AWS_SECRET_ACCESS_KEY
GH_APP_PRIVATE_KEY
```

Variables:

```text
AWS_REGION=ap-south-1
AWS_ACCOUNT_ID=588804759102
TF_STATE_BUCKET=retail-store-tfstate-588804759102-ap-south-1
APP_AWS_PRINCIPAL_ARN=arn:aws:iam::588804759102:user/retail-store-app-cicd
GH_APP_ID=6244729
GH_APP_INSTALLATION_ID=193542256
ARC_TARGET_REPOSITORY=https://github.com/Honeyshah624/retail-store-app
```

The GitHub App must have access to `retail-store-app`. Keep the private key in
GitHub Secrets; never commit the PEM file.

## Terraform state

Migration must continue using the existing bucket and keys:

```text
s3://retail-store-tfstate-588804759102-ap-south-1/retail-store/dev/persistent/terraform.tfstate
s3://retail-store-tfstate-588804759102-ap-south-1/retail-store/dev/ephemeral/terraform.tfstate
```

Do not create a replacement state bucket or change these keys during repository
migration.

## Local checks

Install Terraform, `yq` v4 and `jq`, then run:

```bash
git diff --check
bash -n scripts/*.sh
terraform fmt -check -recursive
bash tests/integration/static-acceptance.sh
```

Infrastructure workflows create or delete billable AWS resources. Only
`retail-store-orchestrator` schedules the lifecycle; the old `Terraform_eks`
"EKS Daily Lifecycle" workflow is disabled. Never enable both schedulers at the
same time.
