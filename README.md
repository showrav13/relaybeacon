# RelayBeacon

A small, observable webhook relay service for e-commerce-to-ERP events — taken end to end through the full DevOps lifecycle: containerisation, CI/CD with security gates, AWS infrastructure as code, Kubernetes deployment, and a complete Prometheus/Grafana/Loki observability stack.

When a store sends order or product webhooks to an ERP, events get lost when the ERP is slow or down, and retries can create duplicates. RelayBeacon sits in between: it verifies each webhook's HMAC signature, forwards it to the downstream ERP with an idempotency key, retries transient failures with bounded exponential backoff, and exposes metrics and structured logs for every step.

> **Status:** work in progress. The project is being added step by step: application service, tests, container setup and pull-request CI first, then AWS deployment, Kubernetes manifests and the observability stack; see the roadmap below.

## What is included

- **Application:** Express service with HMAC-verified webhook intake, topic allowlist, idempotency keys, bounded retries, health and Prometheus metrics endpoints, structured JSON logging, environment-based configuration and graceful shutdown
- **Containerisation:** multi-stage Dockerfile, pinned Alpine base image, non-root user, healthcheck, OCI labels
- **CI:** linting, unit tests with coverage, Dockerfile and shell-script linting, and a Trivy vulnerability scan that fails on CRITICAL findings
- **Local operations:** Docker Compose with healthcheck, restart policy, resource limits, read-only filesystem and dropped capabilities, plus a mock ERP for end-to-end demos

Planned next: GitHub Actions deployment to AWS EC2 via SSM with automatic rollback, Terraform with S3 remote state, Kubernetes on kind with HPA and rolling updates, and Prometheus, Grafana, Loki, Alloy, Node Exporter and cAdvisor provisioned as code.

## Quick start

Prerequisites: Node.js 22+ for running the app directly, or Docker with Compose v2 for the containerised setup.

### Run the full demo (RelayBeacon + mock ERP)

```bash
DOWNSTREAM_URL=http://mock-erp:9090/events docker compose --profile demo up --build
```

In another terminal, send a signed sample webhook:

```bash
node examples/send-webhook.js orders/create
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```

To watch the retry logic work, make the mock ERP fail its first two requests:

```bash
MOCK_ERP_FAIL_TIMES=2 DOWNSTREAM_URL=http://mock-erp:9090/events docker compose --profile demo up --build
node examples/send-webhook.js orders/create
# -> {"status":"forwarded",...,"attempts":3,...}
```

### Run only RelayBeacon

```bash
docker compose up --build
curl http://localhost:8080/
curl http://localhost:8080/health
```

Without `DOWNSTREAM_URL`, RelayBeacon runs in accept-only mode: webhooks are verified and acknowledged with `202`, but not forwarded.

### Run locally without Docker

```bash
cd app
npm ci
WEBHOOK_SECRET=dev-secret-change-me npm start
```

### Run the tests

```bash
cd app
npm run lint
npm run test:coverage
```

## Endpoints

| Endpoint | Description |
| --- | --- |
| `GET /` | Service greeting, status and version |
| `GET /health` | Liveness/readiness check used by Docker, Kubernetes and deploy smoke tests |
| `GET /metrics` | Prometheus metrics (HTTP and webhook) |
| `POST /webhooks/:source` | Receive, verify and forward a webhook (`shopify`, `magento`, `generic`) |

Webhook requests must carry:

- `x-shopify-topic` (or `x-webhook-topic`) — must be on the topic allowlist
- `x-relaybeacon-signature: sha256=<hex HMAC-SHA256 of the raw body>` — or Shopify's `x-shopify-hmac-sha256` (base64)
- Optionally `x-shopify-webhook-id` / `x-event-id` — used as the downstream idempotency key; otherwise a SHA-256 of the payload is used, so sender retries map to the same key

Responses: `202` forwarded/accepted, `400` unsupported source/topic, `401` invalid signature, `413` payload too large, `502` downstream rejected or unavailable after retries, `503` webhook secret not configured.

## Configuration

All configuration comes from environment variables, so the same image runs unchanged in every environment.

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

See `.env.example`. The Compose file ships a clearly marked demo secret for local use only; in production the secret comes from a secret manager or Kubernetes Secret.

## Metrics and logging

HTTP metrics:

- `http_requests_total{method,route,status_code}`
- `http_errors_total{method,route,status_code}` — HTTP 5xx count
- `http_request_duration_seconds` — latency histogram for p50/p95/p99

Webhook metrics:

- `webhook_received_total{source,topic,result}` — `forwarded`, `accepted`, `failed`, `rejected_signature`, `rejected_topic`, `rejected_source`, `not_configured`
- `webhook_retries_total{source,topic}` — rising retries mean the downstream is unhealthy
- `webhook_forward_duration_seconds{source,topic}` — downstream latency histogram

Labels use route templates and allowlisted source/topic values, never raw URLs or payload data, to keep cardinality low. The `/metrics` endpoint itself is excluded from request metrics so Prometheus scrapes do not inflate the request rate.

Every request and webhook outcome emits one structured JSON log line to stdout. Payloads and secrets are never logged. The container does not manage log files; a collector (Grafana Alloy) will ship these logs to Loki.

## Container image

- Multi-stage build: production dependencies are installed in a separate stage; the runtime image contains only `node_modules` and `src/`
- Base image pinned to `node:22.14.0-alpine3.21`
- Runs as the non-root `appuser`
- `HEALTHCHECK` probes `/health` using Node's built-in `fetch`, so no extra tools are installed
- `tini` runs as PID 1 and forwards `SIGTERM` to Node for graceful shutdown
- OCI labels carry title, version, revision and source

Final image size: _to be recorded after the first local build._

## Continuous integration

`.github/workflows/ci.yml` runs on every pull request and on pushes to `main`:

1. ESLint, unit tests and coverage (uploaded as a build artifact)
2. Hadolint for the Dockerfile and ShellCheck for shell scripts
3. Docker image build and Trivy scan — the pipeline fails on CRITICAL vulnerabilities

## Project structure

```text
.
├── app/
│   ├── src/
│   │   ├── config.js      # environment-based configuration
│   │   ├── metrics.js     # Prometheus metrics
│   │   ├── webhook.js     # HMAC verification and retrying forward
│   │   ├── app.js         # Express app and endpoints
│   │   └── server.js      # startup and graceful shutdown
│   └── test/
├── examples/
│   ├── mock-erp.js        # demo downstream ERP (can simulate failures)
│   └── send-webhook.js    # sends a signed sample webhook
├── docs/
│   ├── architecture.md
├── scripts/               # operational automation (planned)
├── .github/workflows/
├── Dockerfile
└── docker-compose.yml
```

## Design decisions

- **A real, small service instead of hello-world:** webhook relaying is a genuine e-commerce integration problem — signature verification, idempotency and retry semantics — small enough to operate properly, meaningful enough to monitor.
- **Stateless by design:** no database or queue in this version, so the same image runs on Compose, EC2 and Kubernetes replicas without coordination. Production would add a queue (SQS/Kafka), persistent dedupe and a dead-letter queue; see "What I would improve".
- **Retries only on transient failures:** network errors, timeouts and downstream 5xx are retried with exponential backoff and jitter; a downstream 4xx is returned immediately because replaying the identical payload cannot succeed.
- **Idempotency key on every forward:** derived from the sender's event ID, or a payload hash fallback, so retries are safe for the downstream to deduplicate.
- **Alpine over distroless:** distroless is smaller, but no shell makes debugging and healthchecks harder. Pinned Alpine with a non-root user and dropped capabilities is the pragmatic trade-off here.
- **Configuration via environment:** twelve-factor style config lets one immutable image move between environments without rebuilds. The downstream URL is operator-configured, never user input, so there is no SSRF surface.
- **JSON logs to stdout, payloads never logged:** containers should not manage log files, and webhook payloads may contain customer data.

## Security considerations

- HMAC-SHA256 signature verification over the raw body with timing-safe comparison; unsigned or badly signed webhooks are rejected before any forwarding
- Topic and source allowlists; 256 KB payload limit
- No secrets in code or image; the webhook secret is injected at runtime
- Non-root container user, read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`
- Pinned base image and dependency lockfile for reproducible builds
- CI fails on CRITICAL image vulnerabilities

## Roadmap

- [x] Webhook relay service: HMAC verification, allowlists, idempotency, bounded retries
- [x] `/`, `/health`, `/metrics`, JSON logging, graceful shutdown
- [x] Unit tests and coverage
- [x] Multi-stage Dockerfile and Docker Compose setup with mock ERP demo
- [x] Pull-request CI: lint, test, coverage, Hadolint, ShellCheck, Trivy
- [ ] Multi-architecture image build and push to GHCR with SHA + semver tags
- [ ] Terraform: EC2, security group, IAM instance profile, CloudWatch Logs, S3 remote state
- [ ] Automated deploy to EC2 via SSM with smoke test and rollback
- [ ] Kubernetes manifests: Deployment, Service, Ingress, ConfigMap, Secret, HPA
- [ ] Observability: Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor
- [ ] `system_health.sh` automation script with thresholds and exit codes
- [ ] Architecture diagram, dashboard screenshots and AWS cost estimate

## What I would improve with more time

- Durable queue (SQS/Kafka) between intake and forwarding, with a dead-letter queue and replay tooling
- Persistent event deduplication (Postgres/Redis) instead of relying on downstream idempotency alone
- Per-source rate limiting and signature secret rotation
- Alertmanager routing to Slack, distributed tracing with OpenTelemetry

## AI assistance

AI tools were used during development for planning, code generation and documentation. Every part of this project has been reviewed and can be explained by the author.

## License

MIT — see [LICENSE](LICENSE).
