# Architecture

## Current state

```mermaid
flowchart LR
    Store[Store<br/>Shopify / Magento] -->|signed webhook| RB[RelayBeacon<br/>verify HMAC, allowlist,<br/>idempotency key, retries]
    RB -->|forward| ERP[Downstream ERP<br/>mock ERP in demo]
    Dev[Developer] -->|push / pull request| GH[GitHub]
    GH --> CI[GitHub Actions CI<br/>lint, test, coverage,<br/>Hadolint, ShellCheck, Trivy]
    RB -->|JSON logs to stdout| Logs[Container logs]
    RB -->|Prometheus metrics| Metrics[/metrics endpoint/]
```

## Target state

```mermaid
flowchart LR
    Store[Store] -->|signed webhook| RB[RelayBeacon]
    RB -->|forward + idempotency key| ERP[ERP]
    Dev[Developer] -->|merge to main| GH[GitHub]
    GH --> CI[CI: lint, test, scan]
    CI --> GHCR[GHCR image registry<br/>SHA + semver tags]
    GHCR -->|SSM deploy + smoke test| EC2[AWS EC2<br/>Terraform-provisioned]
    EC2 --> CW[CloudWatch Logs]
    GHCR --> K8s[Kubernetes on kind<br/>2 replicas, HPA, rolling update]
    RB -->|/metrics| Prom[Prometheus]
    NodeExp[Node Exporter] --> Prom
    CAdv[cAdvisor] --> Prom
    Alloy[Grafana Alloy] -->|container logs| Loki[Loki]
    Prom --> Grafana[Grafana dashboards<br/>webhook success, latency, retries]
    Loki --> Grafana
```

This diagram will be updated as each stage lands, with screenshots of the Grafana dashboards and evidence of a successful deploy and rollback.
