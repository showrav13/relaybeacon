# Deployment: GHCR image and EC2 deploy via SSM

## How it flows

```text
push to main
  -> GitHub Actions builds linux/amd64 + linux/arm64 image
  -> image pushed to ghcr.io/showrav13/relaybeacon
       tags: sha-<full commit SHA> and v<version from app/package.json>
  -> deploy job assumes an AWS IAM role through GitHub OIDC
       (no AWS access keys are stored in GitHub)
  -> AWS Systems Manager (SSM) runs scripts/deploy-on-ec2.sh on the EC2 instance
  -> the script updates IMAGE_TAG in /opt/relaybeacon/.env,
     pulls the image, restarts the Compose service
  -> smoke test: GET http://127.0.0.1:8080/health on the instance
  -> if the smoke test fails, the script automatically rolls back
     to the previous IMAGE_TAG and the workflow run is marked failed
```

## One-time setup

1. Merge this branch and let the workflow publish the first image.
2. In GitHub, open the published `relaybeacon` package settings and set
   its visibility to **public**, so the EC2 instance can pull it without
   a registry login. (Alternatively keep it private and log in to GHCR on
   the instance with a read-only token; that token then has to be managed
   as a secret, which this setup deliberately avoids.)
3. Apply the Terraform configuration in `terraform/` (see
   `terraform/README.md`). It creates the EC2 instance, the OIDC deploy
   role, and prints the values needed below.
4. In this repository, go to **Settings -> Secrets and variables ->
   Actions -> Variables** and add:

   | Variable | Value |
   | --- | --- |
   | `AWS_ROLE_ARN` | Terraform output `github_deploy_role_arn` |
   | `AWS_REGION` | The region Terraform deployed to, e.g. `ap-southeast-1` |
   | `EC2_INSTANCE_ID` | Terraform output `instance_id` |

   These are variables, not secrets: none of them is sensitive on its
   own. Access is controlled by the IAM role trust policy, which only
   allows this repository's `production` environment to assume the role.

## Behaviour before AWS is configured

If `AWS_ROLE_ARN` or `EC2_INSTANCE_ID` is not set, the deploy job is
**skipped** and a notice explains why. The image is still built and
pushed, and the workflow run stays green. Once both variables are set,
every push to `main` deploys automatically. The workflow can also be
started manually from the Actions tab (`workflow_dispatch`); deploys
only run from the `main` branch.

## Rollback

- Automatic: a failed `/health` smoke test restores the previous
  `IMAGE_TAG` recorded in `/opt/relaybeacon/.previous-tag`.
- Manual: re-run the deploy with an older SHA tag, for example through
  SSM: `/tmp/deploy-on-ec2.sh ghcr.io/showrav13/relaybeacon:sha-<old-sha>`,
  or set `IMAGE_TAG` in `/opt/relaybeacon/.env` and run
  `docker compose pull app && docker compose up -d app` on the instance.
  Because every image is tagged with its commit SHA, the exact previous
  build is always available.

## Evidence to keep

After the first successful deploy, keep a screenshot or the log of the
green workflow run (build + deploy jobs) and, if the AWS resources are
destroyed after testing, the SSM command output showing the health
check passing. Save them under `docs/evidence/` before linking them
from the README.
