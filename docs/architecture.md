# Architecture

RelayBeacon is one stateless container image that runs in three
places: locally through Docker Compose, on a single EC2 instance
provisioned by Terraform, and as replicas on a local Kubernetes
(kind) cluster. The delivery and observability machinery around it is
the same in each case.

## Delivery flow: commit to EC2

```mermaid
flowchart LR
    Dev[Developer] -->|pull request| CI[GitHub Actions CI<br/>lint, test, coverage,<br/>Hadolint, ShellCheck, Trivy]
    CI -->|merge to main| CD[GitHub Actions CD<br/>multi-arch build<br/>linux/amd64 + linux/arm64]
    CD --> GHCR[GHCR<br/>ghcr.io/showrav13/relaybeacon<br/>sha + version tags]
    CD -->|OIDC, no stored keys| Role[AWS IAM deploy role<br/>scoped to this repo<br/>production environment]
    Role -->|SSM Run Command| EC2[EC2 instance<br/>Terraform, default VPC<br/>no SSH ingress]
    GHCR -->|docker compose pull| EC2
    EC2 -->|poll /health<br/>rollback on failure| EC2
    EC2 --> CW[CloudWatch Logs<br/>14-day retention]
```

Key points:

- The image is built once and promoted by immutable SHA tag; deploys
  and rollbacks are tag changes, never rebuilds.
- GitHub reaches AWS through OIDC. The deploy role can only send SSM
  commands to the RelayBeacon instance and read their results.
- The instance records its previous `IMAGE_TAG` before each deploy;
  a failed `/health` smoke test restores it automatically.

## Request flow

```mermaid
flowchart LR
    Store[Store<br/>Shopify / Magento] -->|signed webhook| RB[RelayBeacon<br/>verify HMAC, allowlist,<br/>idempotency key, retries]
    RB -->|forward with<br/>X-Idempotency-Key| ERP[Downstream ERP<br/>mock ERP in demo]
    RB -->|JSON logs to stdout| Logs[Container logs]
    RB -->|Prometheus metrics| Metrics[/metrics endpoint/]
```

Retries happen only on transient failures (network errors, timeouts,
downstream 5xx) with bounded exponential backoff and jitter.
Downstream 4xx responses are returned immediately. Payloads and
secrets are never logged.

## Kubernetes flow

```mermaid
flowchart LR
    GHCR[GHCR image] --> Deploy[Deployment<br/>2 replicas, maxUnavailable 0]
    Deploy --> Pods[Pods<br/>probes on /health<br/>requests/limits, non-root<br/>read-only root filesystem]
    Svc[Service] --> Pods
    Ing[Ingress<br/>relaybeacon.local] --> Svc
    HPA[HPA<br/>CPU 70%, 2-5 replicas] --> Deploy
    CM[ConfigMap] --> Pods
    Sec[Secret<br/>created with kubectl] --> Pods
```

Rolling updates only remove a pod after its replacement passes the
readiness probe, and `kubectl rollout undo` returns to the previous
ReplicaSet. The HPA needs metrics-server in the cluster. See
[kubernetes.md](kubernetes.md) for the walkthrough and the production
EKS differences.

## Observability flow

```mermaid
flowchart LR
    App[RelayBeacon<br/>/metrics] --> Prom[Prometheus<br/>7-day retention<br/>alert rules]
    NodeExp[Node Exporter<br/>host metrics] --> Prom
    CAdv[cAdvisor<br/>container metrics] --> Prom
    App -->|stdout JSON logs| Alloy[Grafana Alloy<br/>Docker discovery<br/>JSON parsing]
    Alloy --> Loki[Loki<br/>7-day retention]
    Prom --> Grafana[Grafana<br/>provisioned dashboards<br/>only exposed service]
    Loki --> Grafana
```

Only Grafana publishes a host port (3000). Prometheus, Loki, Alloy,
Node Exporter and cAdvisor stay on an internal Docker network. Log
labels are limited to container, service and level to keep Loki
cardinality low. See [observability.md](observability.md) for alert
thresholds, mount/privilege trade-offs and the error-spike
investigation walkthrough.

## Evidence

Live-run evidence is added here as each stage is executed:

- **TODO:** first successful deploy workflow run (link or screenshot
  under `docs/evidence/`)
- Grafana dashboard screenshots from a real local run:
  `docs/evidence/observability/application-dashboard.png`,
  `host-dashboard.png` and `containers-dashboard.png`
  (also embedded in the main README)
- Final Docker image size: 162 MB, recorded in the main README
