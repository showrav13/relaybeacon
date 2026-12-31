# Observability: Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor

## Start the stack

The observability services live in their own Compose file so the main
`docker-compose.yml` stays exactly as it was. Run both files together:

```bash
GRAFANA_ADMIN_PASSWORD='<choose-a-password>' \
  docker compose -f docker-compose.yml -f docker-compose.observability.yml up --build
```

- Grafana: <http://localhost:3000> (user `admin`, password from the
  environment variable above; there is no default password)
- RelayBeacon: <http://localhost:8080/health>
- Prometheus, Loki, Alloy, Node Exporter and cAdvisor publish **no**
  host ports. They talk to each other on an internal Docker network;
  Grafana reaches them through its provisioned datasources.

Generate some traffic so the dashboards have data:

```bash
node examples/send-webhook.js orders/create
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```

Stop everything with:

```bash
docker compose -f docker-compose.yml -f docker-compose.observability.yml down
```

Add `-v` only if you also want to delete the Prometheus, Grafana and
Loki data volumes.

## What collects what

| Component | Job | Retention |
| --- | --- | --- |
| Prometheus | Scrapes `app:8080/metrics`, Node Exporter and cAdvisor every 15s; evaluates alert rules | 7 days (`--storage.tsdb.retention.time=7d`) |
| Grafana | Dashboards and log exploration; datasources and dashboards are provisioned from files in `observability/grafana/` | n/a |
| Loki | Stores container logs shipped by Alloy | 7 days (`retention_period: 168h`, compactor enforced) |
| Grafana Alloy | Discovers Docker containers, streams their logs, parses RelayBeacon JSON lines | n/a |
| Node Exporter | Host CPU, memory, disk and network metrics | n/a |
| cAdvisor | Per-container CPU, memory and network metrics | n/a |

All images are pinned to exact versions in
`docker-compose.observability.yml`.

## Dashboards (provisioned as code)

In Grafana, open the **RelayBeacon** folder:

1. **RelayBeacon - Application** - HTTP request rate, 5xx error rate,
   latency p50/p95/p99, webhook outcomes by result, forward retries,
   and a Loki log panel for the app container beside the metrics.
2. **RelayBeacon - Host** - CPU, memory, disk by mountpoint, network
   receive/transmit, load average.
3. **RelayBeacon - Containers** - per-container CPU, memory working
   set, memory as a percentage of each container's limit, network,
   and the app log panel.

Dashboard JSON lives in `observability/grafana/dashboards/`; edit the
files, not the Grafana UI, so changes survive a fresh volume.

### Screenshots to capture

After the stack has real traffic, save one screenshot of each dashboard
(with data visible, last 1 hour) to:

- `docs/evidence/observability/application-dashboard.png`
- `docs/evidence/observability/host-dashboard.png`
- `docs/evidence/observability/containers-dashboard.png`

Then link them from the README. Do not add placeholder images.

## Logs and labels

Alloy reads every container's stdout/stderr through the Docker socket,
parses RelayBeacon's JSON log lines, and labels streams only with
`container`, `service` and `level` (pino numeric levels: 30 info,
40 warn, 50 error). Event IDs, topics and payloads are never labels,
which keeps Loki cardinality low. Useful LogQL:

```logql
{container="relaybeacon"}
{container="relaybeacon", level="50"}
{service="app"} |= "webhook"
```

## Alerts

Rules live in `observability/prometheus/alerts.yml`. There is no
Alertmanager yet, so alerts fire inside Prometheus; routing them to
Slack or email is a listed improvement. Current rules:

| Alert | Fires when | Why this threshold |
| --- | --- | --- |
| `RelayBeaconDown` | App unscrapeable for 1m | Ignores one missed scrape, still fast for a real outage |
| `RelayBeaconHighErrorRate` | >5% 5xx for 5m | Separates a brief downstream blip from sustained failure |
| `RelayBeaconHighLatencyP95` | p95 > 1s for 5m | Senders time out in seconds; 1s p95 is the early warning |
| `WebhookRetriesHigh` | >0.1 retries/s for 10m | The ERP is unhealthy, not just briefly busy |
| `HostDiskAlmostFull` | Root fs >85% for 10m | Leaves time to clean images/logs before Docker breaks |
| `ContainerMemoryNearLimit` | >90% of memory limit for 5m | Next spike risks an OOM kill |

## Mounts and privileges (the honest trade-offs)

- **Alloy** mounts `/var/run/docker.sock` read-only. That socket is
  effectively root-equivalent on the host, so Alloy publishes no ports
  and sits on the internal network only. On a multi-tenant host, prefer
  a socket proxy or a node-level agent with narrower permissions.
- **cAdvisor** runs `privileged: true` with read-only views of `/`,
  `/sys`, `/var/run`, `/var/lib/docker` and `/dev/disk`, plus
  `/dev/kmsg`. This is what cAdvisor needs to read cgroup data; it also
  publishes no ports. Some hardened hosts can drop `--privileged` with
  specific capabilities, at the cost of missing metrics.
- **Node Exporter** mounts host `/proc`, `/sys` and `/` read-only
  (`rslave` propagation) so it reports host numbers, not container
  numbers. It is not privileged and publishes no ports.

## Investigating an error spike (walkthrough)

1. **See it:** the Application dashboard error-rate panel rises, or
   `RelayBeaconHighErrorRate` fires. Note the time window.
2. **Narrow it:** check "Webhook outcomes by result". Rising
   `rejected_signature` points at a sender secret/config problem;
   rising `failed` plus the retries panel points at the downstream ERP.
3. **Read the logs:** in the Loki panel (or Explore), run
   `{container="relaybeacon", level="50"}` for the same window. Log
   lines carry the event ID and outcome, never the payload, so one
   failing event can be followed across its retry attempts.
4. **Check the host:** the Host and Containers dashboards rule out CPU,
   memory-limit or disk pressure on RelayBeacon itself.
5. **Confirm recovery:** error rate and retries return to baseline and
   a fresh signed webhook (`node examples/send-webhook.js orders/create`)
   returns `202` with `status: "forwarded"`.

To rehearse this safely, run the demo profile with a failing mock ERP
and watch the retry and error panels move:

```bash
MOCK_ERP_FAIL_TIMES=2 DOWNSTREAM_URL=http://mock-erp:9090/events \
  GRAFANA_ADMIN_PASSWORD='<choose-a-password>' \
  docker compose -f docker-compose.yml -f docker-compose.observability.yml \
  --profile demo up --build
node examples/send-webhook.js orders/create
```
