# Terraform: RelayBeacon on AWS EC2

This configuration creates everything the deploy workflow needs:

- One EC2 instance (Amazon Linux 2023, default VPC) running RelayBeacon
  through Docker Compose from `/opt/relaybeacon`
- A security group that opens **only the app port** (8080 by default).
  There is no SSH access and no key pair; administration and deploys
  go through AWS Systems Manager (SSM)
- An IAM instance profile limited to SSM plus writing container logs to
  this project's CloudWatch log group (14-day retention by default)
- A GitHub OIDC deploy role that only this repository's `production`
  environment can assume, and that can only send SSM commands to this
  instance
- Remote Terraform state in S3 with DynamoDB state locking

## Cost warning

A `t3.micro` instance, a 20 GiB gp3 volume, a public IPv4 address and
CloudWatch Logs can all cost money once Free Tier allowances run out.
Before applying:

1. Turn on an AWS Budgets alert for a small monthly amount.
2. Check whether your account still has Free Tier eligibility and
   whether `t3.micro` is Free Tier eligible in your region.
3. Destroy the resources as soon as testing is finished (below).

## Prerequisites

- Terraform >= 1.5 and the AWS CLI, authenticated to your account
- The RelayBeacon image already published to GHCR and set to **public**
  (the instance pulls `ghcr.io/showrav13/relaybeacon:<tag>` without a
  registry login). Merge the CI/CD branch and let it publish first.

## 1. Bootstrap the state backend (once)

Terraform cannot store its state in a bucket that Terraform itself is
about to create, so create the bucket and lock table once with the CLI.
Replace the bucket suffix and region with your own values; bucket names
must be globally unique.

```bash
export AWS_REGION=ap-southeast-1
export STATE_BUCKET=relaybeacon-terraform-state-<your-account-suffix>

aws s3api create-bucket --bucket "$STATE_BUCKET" --region "$AWS_REGION" \
  --create-bucket-configuration LocationConstraint="$AWS_REGION"
aws s3api put-bucket-versioning --bucket "$STATE_BUCKET" \
  --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket "$STATE_BUCKET" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-public-access-block --bucket "$STATE_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

aws dynamodb create-table --table-name relaybeacon-terraform-locks \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST --region "$AWS_REGION"
```

(For `us-east-1`, omit `--create-bucket-configuration`.)

Then copy `backend.hcl.example` to `backend.hcl`, fill in the bucket
and region, and keep the copy out of git — it is already gitignored.

> Newer Terraform versions can use S3 native locking (`use_lockfile =
> true` in `backend.hcl`) instead of the DynamoDB table. The DynamoDB
> setup above works with every supported version here, so it is the
> documented default.

## 2. Plan and apply

```bash
cd terraform
cp staging.tfvars.example staging.tfvars   # adjust values, do not commit
export TF_VAR_webhook_secret="<a-real-secret>"   # optional but recommended

terraform init -backend-config=backend.hcl
terraform fmt -check
terraform validate
terraform plan -var-file=staging.tfvars
terraform apply -var-file=staging.tfvars
```

Keep the plan/apply output as evidence (screenshot or saved log) before
destroying anything.

Note on the webhook secret: it is written into the instance user data
and `/opt/relaybeacon/.env` (mode 600), and it exists in Terraform
state. Protect the state bucket accordingly. A stricter setup would
fetch the secret from SSM Parameter Store or Secrets Manager at boot;
that is listed as an improvement in the main README.

If your account already has a GitHub OIDC provider
(`token.actions.githubusercontent.com`), set
`create_github_oidc_provider = false` in your tfvars so Terraform
reuses it instead of failing with "already exists".

## 3. Connect GitHub Actions

From `terraform output`, set these repository **variables** (Settings ->
Secrets and variables -> Actions -> Variables):

| Variable | Terraform output |
| --- | --- |
| `AWS_ROLE_ARN` | `github_deploy_role_arn` |
| `AWS_REGION` | the region you deployed to |
| `EC2_INSTANCE_ID` | `instance_id` |

Then push to `main` (or re-run the deploy workflow) and watch the
deploy job run the SSM command and pass the `/health` smoke test.

Verify the service directly too:

```bash
curl "$(terraform output -raw app_url)/health"
```

## 4. Destroy after testing

```bash
terraform destroy -var-file=staging.tfvars
```

This removes the instance, security group, IAM roles and log group.
The state bucket and lock table are **not** managed by this
configuration; delete them manually when you no longer need the state:

```bash
aws s3 rm "s3://$STATE_BUCKET" --recursive
aws s3api delete-bucket --bucket "$STATE_BUCKET"
aws dynamodb delete-table --table-name relaybeacon-terraform-locks --region "$AWS_REGION"
```

Double-check the AWS console afterwards (EC2, EBS volumes, Elastic IPs,
CloudWatch log groups) so nothing keeps billing.
