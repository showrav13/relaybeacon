# Changelog

## Unreleased

- RelayBeacon webhook relay service: HMAC-SHA256 verification (RelayBeacon hex and Shopify base64 headers), source/topic allowlists, idempotency keys, bounded exponential-backoff retries on transient downstream failures.
- `/`, `/health` and `/metrics` endpoints with HTTP and webhook Prometheus metrics, structured JSON logging, environment-based configuration and graceful shutdown.
- Unit tests for endpoints, signature verification, retry and failure paths, with coverage reporting.
- Multi-stage Dockerfile (pinned Alpine base, non-root user, healthcheck, OCI labels) and hardened Docker Compose setup with a mock ERP demo profile.
- GitHub Actions CI: ESLint, tests, coverage artifact, Hadolint, ShellCheck and Trivy CRITICAL gate.
