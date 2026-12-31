# RelayBeacon

A small, observable webhook relay service for e-commerce-to-ERP events,
taken end to end through the full DevOps lifecycle: containerisation,
CI/CD with security gates, AWS infrastructure as code, Kubernetes
deployment, and a complete Prometheus/Grafana/Loki observability stack.

When a store sends order or product webhooks to an ERP, events get lost
when the ERP is slow or down, and retries can create duplicates.
RelayBeacon sits in between: it verifies each webhook's HMAC signature,
forwards it to the downstream ERP with an idempotency key, retries
transient failures with bounded exponential backoff, and exposes
metrics and structured logs for every step.

> **Status:** the application, tests, container setup, CI, GHCR
> publishing workflow, Terraform configuration, Kubernetes manifests,
> observability stack and health script are all in this repository.
> The dashboard screenshots below are from a real local run, and the
> live AWS deploy evidence below is from a real run on
> 31 December 2026.

## What is included

- **Application:** Express service with HMAC-verified webhook intake,
  topic allowlist, idempotency keys, bounded retries, health and
  Prometheus metrics endpoints, structured JSON logging,
  environment-based configuration and graceful shutdown
- **Containerisation:** multi-stage Dockerfile, pinned Alpine base
  image, non-root user, healthcheck, OCI labels, hardened Compose
  setup with a mock ERP demo
- **CI:** linting, unit tests with coverage, Dockerfile and shell-script
  linting, and a Trivy vulnerability scan that fails on CRITICAL
  findings
- **CD:** multi-architecture (`linux/amd64` + `linux/arm64`) image
  published to GHCR with SHA and version tags, then deployed to EC2
  through AWS Systems Manager with a `/health` smoke test and automatic
  rollback to the previous tag
- **Infrastructure:** Terraform for EC2, security group, IAM instance
  profile, CloudWatch Logs, GitHub OIDC deploy role, and S3 remote
  state with locking
- **Kubernetes:** Kustomize manifests for a local kind cluster - 2
  replicas, probes, resource requests/limits, ConfigMap, Secret,
  Ingress, CPU-based HPA, zero-downtime rolling updates
- **Observability:** Prometheus, Grafana, Loki, Grafana Alloy, Node
  Exporter and cAdvisor, with dashboards and alert rules provisioned
  as code
- **Operations:** `scripts/system_health.sh` host health check with
  thresholds, JSON output, log rotation and alert-friendly exit codes

## Prerequisites

- Node.js 22+ to run the app or tests directly, **or** Docker with
  Compose v2 for the containerised setup
- For AWS deployment: Terraform >= 1.5 and the AWS CLI
- For Kubernetes: `kubectl` and `kind`

## Quick start

### Run the full demo (RelayBeacon + mock ERP)

```bash
docker compose --profile demo up --build
```

In another terminal, send a signed sample webhook:

```bash
DOWNSTREAM_URL=http://mock-erp:9090/events docker compose --profile demo up --build
node examples/send-webhook.js orders/create
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```

To watch the retry logic work, make the mock ERP fail its first two
requests; the webhook should still be forwarded on the third attempt:

```bash
MOCK_ERP_FAIL_TIMES=2 DOWNSTREAM_URL=http://mock-erp:9090/events docker compose --profile demo up --build
node examples/send-webhook.js orders/create
# -> {"status":"forwarded",...,"attempts":3,...}
```

### Run only RelayBeacon

```bash
docker compose up --build
curl http://localhost:8080/health
```

### Run locally without Docker

```bash
cd app
npm ci
WEBHOOK_SECRET=local-demo-secret npm start
```

### Run the tests

```bash
cd app
npm ci
npm run lint
npm run test:coverage
```

### Run the observability stack

```bash
GRAFANA_ADMIN_PASSWORD='<choose-a-password>' \
  docker compose -f docker-compose.yml -f docker-compose.observability.yml up --build
```

Grafana is at <http://localhost:3000> (user `admin`); the RelayBeacon
dashboards are in the **RelayBeacon** folder. Only Grafana is exposed
to the host. Full detail, alert thresholds and an error-spike
investigation walkthrough: [docs/observability.md](docs/observability.md).

Dashboard screenshots from a real local run (31 December 2026):

![Application dashboard](docs/evidence/observability/application-dashboard.png)

![Host dashboard](docs/evidence/observability/host-dashboard.png)

![Containers dashboard](docs/evidence/observability/containers-dashboard.png)

### Run the host health script

```bash
./scripts/system_health.sh
./scripts/system_health.sh --json
./scripts/system_health.sh --help
```

Exit code 0 means healthy, 1 means a threshold was exceeded
(`[WARNING]` lines explain which), 2 means a usage or collection
error. Cron and systemd timer examples for running it every 5 minutes
are in `scripts/examples/`; see [docs/health-script.md](docs/health-script.md).

## Endpoints

| Endpoint | Description |
| --- | --- |
| `GET /` | Service greeting, status and version |
| `GET /health` | Liveness/readiness check used by Docker, Kubernetes and deploy smoke tests |
| `GET /metrics` | Prometheus metrics (HTTP and webhook) |
| `POST /webhooks/:source` | Receive, verify and forward a webhook (`shopify`, `magento`, `generic`) |

Webhook requests must carry:

- `x-shopify-topic` (or `x-webhook-topic`) - must be on the topic allowlist
- `x-relaybeacon-signature: sha256=<hex HMAC-SHA256 of the raw body>` -
  or Shopify's `x-shopify-hmac-sha256` (base64)
- Optionally `x-shopify-webhook-id` / `x-event-id` - used as the
  downstream idempotency key; otherwise a SHA-256 of the payload is
  used, so sender retries map to the same key

Responses: `202` forwarded/accepted, `400` unsupported source/topic,
`401` invalid signature, `413` payload too large, `502` downstream
rejected or unavailable after retries, `503` webhook secret not
configured.

## Configuration

All configuration comes from environment variables, so the same image
runs unchanged in every environment.

| Variable | Default | Description |
| --- | --- | --- |
| `PORT` | `8080` | HTTP port |
| `LOG_LEVEL` | `info` | Pino log level |
| `APP_ENV` | `development` | Environment name shown in logs and `/health` |
| `APP_VERSION` | `1.0.0` | Version reported by `/` and `/health` |
| `WEBHOOK_SECRET` | _(empty)_ | HMAC secret for verifying webhooks; required to accept webhooks |
| `WEBHOOK_TOPICS` | `orders/create,orders/updated,products/create,products/update,inventory/update` | Comma-separated topic allowlist |
| `DOWNSTREAM_URL` | _(empty)_ | ERP endpoint to forward to; empty means accept-only mode |
| `DOWNSTREAM_TIMEOUT_MS` | `3000` | Per-attempt downstream timeout |
| `DOWNSTREAM_MAX_ATTEMPTS` | `3` | Maximum forward attempts |
| `RETRY_BASE_DELAY_MS` | `200` | Base delay for exponential backoff with jitter |

See `.env.example`. The Compose file ships a clearly marked demo
secret for local use only; in production the secret is injected at
runtime (EC2 `.env` written by Terraform, or a Kubernetes Secret) and
is never committed to git.

## Metrics and logging

HTTP metrics:

- `http_requests_total{method,route,status_code}`
- `http_errors_total{method,route,status_code}` - HTTP 5xx count
- `http_request_duration_seconds` - latency histogram for p50/p95/p99

Webhook metrics:

- `webhook_received_total{source,topic,result}` - `forwarded`,
  `accepted`, `failed`, `rejected_signature`, `rejected_topic`,
  `rejected_source`, `not_configured`
- `webhook_retries_total{source,topic}` - rising retries mean the
  downstream is unhealthy
- `webhook_forward_duration_seconds{source,topic}` - downstream
  latency histogram

Labels use route templates and allowlisted source/topic values, never
raw URLs or payload data, to keep cardinality low. The `/metrics`
endpoint itself is excluded from request metrics so Prometheus scrapes
do not inflate the request rate.

Every request and webhook outcome emits one structured JSON log line
to stdout. Payloads and secrets are never logged. Grafana Alloy ships
container logs to Loki; on EC2 the Docker `awslogs` driver ships them
to CloudWatch Logs.

## Container image

- Multi-stage build: production dependencies are installed in a
  separate stage; the runtime image contains only `node_modules` and
  `src/`
- Base image pinned to `node:22.14.0-alpine3.21`
- Runs as the non-root `appuser`, read-only root filesystem,
  `cap_drop: ALL`, `no-new-privileges`
- `HEALTHCHECK` probes `/health` using Node's built-in `fetch`, so no
  extra tools are installed
- `tini` runs as PID 1 and forwards `SIGTERM` to Node for graceful
  shutdown
- OCI labels carry title, version, revision and source
- Published for `linux/amd64` and `linux/arm64` to
  `ghcr.io/showrav13/relaybeacon`, tagged `sha-<commit>` and
  `v<version>`

Final image size: **171 MB** (`ghcr.io/showrav13/relaybeacon:v1.0.0`, measured with `docker images` on 31 December 2026).
`docker images relaybeacon` after the first local build.**

## CI/CD

`.github/workflows/ci.yml` runs on every pull request and on pushes to
`main`: ESLint, unit tests with coverage, Hadolint, ShellCheck, and a
Docker build scanned by Trivy (the pipeline fails on CRITICAL
vulnerabilities).

`.github/workflows/deploy.yml` runs on pushes to `main` (and manually):
it builds and pushes the multi-architecture image to GHCR with layer
caching, then - once the AWS variables below are set - assumes an IAM
role through GitHub OIDC and deploys to EC2 through SSM. If the AWS
variables are not set yet, the deploy job is skipped with an
explanatory notice and the run stays green. Detail:
[docs/deployment.md](docs/deployment.md).

Deploy evidence (31 December 2026): Terraform applied the staging
stack in `ap-southeast-1`, the app answered `/health` with
`"status":"ok"` on EC2, and the GitHub Actions workflow built and
published the multi-arch image, assumed the AWS deploy role through
OIDC, deployed to EC2 through SSM and passed the `/health` smoke
test: [successful deploy run](https://github.com/showrav13/relaybeacon/actions/runs/52968086562).
The test resources were destroyed after verification.

### Required GitHub variables and secrets

No AWS keys are stored in GitHub. The deploy job uses OIDC.

| Name | Kind | Purpose |
| --- | --- | --- |
| `AWS_ROLE_ARN` | Actions variable | IAM role GitHub Actions assumes (Terraform output `github_deploy_role_arn`) |
| `AWS_REGION` | Actions variable | Region Terraform deployed to |
| `EC2_INSTANCE_ID` | Actions variable | Deploy target (Terraform output `instance_id`) |
| `GITHUB_TOKEN` | Built-in secret | Pushes the image to GHCR; no setup needed |
| `WEBHOOK_SECRET` | Runtime secret | Injected on EC2 via Terraform/`TF_VAR_webhook_secret`, or as a Kubernetes Secret; never committed |
| `GRAFANA_ADMIN_PASSWORD` | Local environment | Grafana admin password for the observability stack; Compose refuses to start without it |

## AWS infrastructure (Terraform)

`terraform/` creates the EC2 instance (default VPC, Amazon Linux
2023), a security group opening only the app port (no SSH), an IAM
instance profile limited to SSM and CloudWatch Logs, the GitHub OIDC
deploy role, and uses S3 remote state with DynamoDB locking. The
instance bootstraps Docker and the Compose plugin, writes
`/opt/relaybeacon/docker-compose.yml` and `.env`, pulls the GHCR image
and starts the service with logs going to CloudWatch.

Bootstrap, apply, evidence and destroy steps - including the state
bucket/lock table creation and a cost warning - are in
[terraform/README.md](terraform/README.md). Staging and production
variable examples are provided; use a separate state key per
environment.

### Estimated monthly AWS cost

Rough estimate for one `t3.micro` in `ap-southeast-1`, running 24/7.
Prices change and Free Tier eligibility depends on the account, so
treat this as an order of magnitude and check the AWS pricing
calculator before relying on it.

| Item | With Free Tier | After Free Tier |
| --- | --- | --- |
| EC2 `t3.micro` (750 h/month) | $0 | ~$7.60 |
| EBS gp3 root volume, 20 GiB | $0 (within 30 GiB) | ~$1.80 |
| Public IPv4 address | ~$3.65 | ~$3.65 |
| CloudWatch Logs (small volume, 14-day retention) | ~$0-1 | ~$0-1 |
| S3 state + DynamoDB lock table | <$0.10 | <$0.10 |
| Data transfer out (demo traffic) | ~$0 | ~$0-1 |
| **Total** | **~$4-5/month** | **~$13-15/month** |

The public IPv4 charge is the main cost while Free Tier lasts.
Destroying the stack after testing (`terraform destroy`) brings the
running cost back to roughly zero apart from the state bucket.

## Kubernetes

`k8s/` contains Kustomize manifests for a local kind cluster:
namespace, Deployment (2 replicas, `maxUnavailable: 0` rolling
updates, `/health` probes, CPU/memory requests and limits, non-root
security context with read-only root filesystem), Service, Ingress,
ConfigMap, and a CPU-based HPA (2-5 replicas). The webhook secret is
created with `kubectl create secret`, never committed.

Full walkthrough - cluster creation, metrics-server for the HPA,
zero-downtime rolling update and `kubectl rollout undo`, and what
would change on production EKS - is in
[docs/kubernetes.md](docs/kubernetes.md).

## Architecture

```mermaid
flowchart LR
    Dev[Developer] -->|pull request| CI[GitHub Actions CI<br/>lint, test, Hadolint,<br/>ShellCheck, Trivy]
    Dev -->|merge to main| CD[GitHub Actions CD<br/>multi-arch build]
    CD --> GHCR[GHCR image registry<br/>sha + version tags]
    CD -->|OIDC assume role| AWS[AWS IAM deploy role]
    AWS -->|SSM Run Command| EC2[EC2 instance<br/>Terraform-provisioned]
    GHCR -->|docker compose pull| EC2
    EC2 -->|/health smoke test<br/>or automatic rollback| EC2
    EC2 --> CW[CloudWatch Logs]
    Store[Store<br/>Shopify / Magento] -->|signed webhook| RB[RelayBeacon<br/>verify HMAC, allowlist,<br/>idempotency key, retries]
    RB -->|forward| ERP[Downstream ERP]
```

Kubernetes flow: the same GHCR image runs as 2 replicas on kind behind
a Service/Ingress, scaled by a CPU HPA, with rolling updates that only
remove a pod after its replacement is Ready.

Observability flow: Prometheus scrapes the app `/metrics`, Node
Exporter and cAdvisor; Alloy discovers containers through the Docker
socket and ships JSON logs to Loki; Grafana reads both through
provisioned datasources and renders the application, host and
container dashboards. See [docs/architecture.md](docs/architecture.md)
for the diagrams in one place.

## Project structure

```text
.
├── app/
│   ├── src/               # Express app, webhook logic, metrics, config
│   └── test/              # Vitest unit tests
├── examples/              # mock ERP + signed webhook sender for demos
├── docs/                  # architecture, deployment, Kubernetes,
│                          # observability and health-script guides
├── k8s/                   # Kustomize manifests + kind cluster config
├── observability/         # Prometheus, Loki, Alloy and Grafana config
├── scripts/               # deploy-on-ec2.sh, system_health.sh, examples
├── terraform/             # AWS infrastructure as code
├── .github/workflows/     # ci.yml (pull requests), deploy.yml (main)
├── Dockerfile
├── docker-compose.yml
└── docker-compose.observability.yml
```

## Design decisions

- **A real, small service instead of hello-world:** webhook relaying is
  a genuine e-commerce integration problem - signature verification,
  idempotency and retry semantics - small enough to operate properly,
  meaningful enough to monitor.
- **Stateless by design:** no database or queue in this version, so
  the same image runs on Compose, EC2 and Kubernetes replicas without
  coordination. Production would add a queue (SQS/Kafka), persistent
  dedupe and a dead-letter queue; see "What I would improve".
- **Retries only on transient failures:** network errors, timeouts
  and downstream 5xx are retried with exponential backoff and jitter;
  a downstream 4xx is returned immediately because replaying the
  identical payload cannot succeed.
- **Idempotency key on every forward:** derived from the sender's
  event ID, or a payload hash fallback, so retries are safe for the
  downstream to deduplicate.
- **Alpine over distroless:** distroless is smaller, but no shell
  makes debugging and healthchecks harder. Pinned Alpine with a
  non-root user and dropped capabilities is the pragmatic trade-off.
- **Configuration via environment:** twelve-factor style config lets
  one immutable image move between environments without rebuilds. The
  downstream URL is operator-configured, never user input, so there
  is no SSRF surface.
- **JSON logs to stdout, payloads never logged:** containers should
  not manage log files, and webhook payloads may contain customer
  data.
- **No SSH anywhere:** EC2 administration and deploys go through SSM;
  GitHub Actions reaches AWS through OIDC with a role scoped to one
  repository environment and one instance. There are no long-lived
  AWS keys to leak or rotate.
- **Deploy by immutable tag:** every image is tagged with its commit
  SHA, the instance records the previous tag, and a failed health
  check rolls back automatically. Rollback is a tag change, not a
  rebuild.
- **Observability as a separate Compose file:** the main Compose file
  stays the simple way to run the service; the monitoring stack layers
  on top without changing it, and only Grafana is exposed.

## Deployment and rollback strategy

1. A pull request must pass CI (lint, tests, Hadolint, ShellCheck,
   Trivy) before merging.
2. Merging to `main` builds the multi-arch image once and pushes it to
   GHCR as `sha-<commit>` and `v<version>`.
3. The deploy job assumes the AWS role via OIDC and uses SSM to run
   `scripts/deploy-on-ec2.sh` on the instance with the new image
   reference.
4. The script records the current `IMAGE_TAG`, updates `.env`, pulls,
   restarts the Compose service, and polls `/health` for up to a
   minute.
5. If the smoke test fails, the script restores the previous tag,
   restarts, verifies health again, and exits non-zero so the workflow
   run is marked failed.
6. Manual rollback is the same script with an older SHA tag; the exact
   previous build is always still in GHCR.

Kubernetes uses the equivalent native mechanism: rolling updates with
`maxUnavailable: 0`, readiness probes gating traffic, and
`kubectl rollout undo` to return to the previous ReplicaSet.

## Security considerations

- HMAC-SHA256 signature verification over the raw body with
  timing-safe comparison; unsigned or badly signed webhooks are
  rejected before any forwarding
- Topic and source allowlists; 256 KB payload limit
- No secrets in code or image; the webhook secret is injected at
  runtime, Grafana refuses to start without an admin password from
  the environment, and no AWS keys exist in GitHub (OIDC only)
- Non-root container user, read-only root filesystem, `cap_drop: ALL`,
  `no-new-privileges`, in Compose and Kubernetes alike
- EC2 security group opens only the app port; no SSH, no key pair;
  instance metadata requires IMDSv2 tokens; root volume is encrypted
- IAM is least-privilege: the instance can use SSM and write its own
  log group; the deploy role can only send SSM commands to that one
  instance and read their results
- Pinned base image, pinned observability images and a dependency
  lockfile for reproducible builds; CI fails on CRITICAL image
  vulnerabilities
- Alloy's Docker socket mount and cAdvisor's privileged mode are the
  two deliberate exceptions, documented with their trade-offs in
  [docs/observability.md](docs/observability.md); both publish no
  ports and sit on an internal network

## Roadmap

- [x] Webhook relay service: HMAC verification, allowlists,
  idempotency, bounded retries
- [x] `/`, `/health`, `/metrics`, JSON logging, graceful shutdown
- [x] Unit tests and coverage
- [x] Multi-stage Dockerfile and Docker Compose setup with mock ERP demo
- [x] Pull-request CI: lint, test, coverage, Hadolint, ShellCheck, Trivy
- [x] Multi-architecture image build and push to GHCR with SHA + semver tags
- [x] Terraform: EC2, security group, IAM instance profile,
  CloudWatch Logs, S3 remote state with locking
- [x] Automated deploy to EC2 via SSM with smoke test and rollback
- [x] Kubernetes manifests: Deployment, Service, Ingress, ConfigMap,
  Secret, HPA
- [x] Observability: Prometheus, Grafana, Loki, Alloy, Node Exporter,
  cAdvisor, dashboards and alerts as code
- [x] `system_health.sh` automation script with thresholds and exit codes
- [x] Record final image size from a real build (171 MB)
- [x] Add dashboard screenshots from a real run
- [x] Link first successful deploy evidence

## What I would improve with more time

- Durable queue (SQS/Kafka) between intake and forwarding, with a
  dead-letter queue and replay tooling
- Persistent event deduplication (Postgres/Redis) instead of relying
  on downstream idempotency alone
- Per-source rate limiting and signature secret rotation
- Fetch the webhook secret from SSM Parameter Store / Secrets Manager
  at boot instead of Terraform user data
- Alertmanager routing to Slack/email, and OpenTelemetry tracing with
  Tempo
- Helm chart for the Kubernetes manifests, image signing with Cosign
  and an SBOM in the publish workflow
- HTTPS in front of the EC2 service (ALB + ACM) instead of plain HTTP
  on port 8080

## AI assistance

AI tools were used during development for planning, code generation
and documentation. Every part of this project has been reviewed and
can be explained by the author.

## License

MIT - see [LICENSE](LICENSE).
