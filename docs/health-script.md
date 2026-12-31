# Host health script

`scripts/system_health.sh` checks the machine RelayBeacon runs on:
CPU usage, memory usage, disk usage for every filesystem, load average,
and the top 5 processes by memory.

## Run it

```bash
./scripts/system_health.sh
./scripts/system_health.sh --json
./scripts/system_health.sh --cpu-threshold 70 --mem-threshold 75 --disk-threshold 85
./scripts/system_health.sh --help
```

Every run appends a timestamped summary line to `health_log.txt`
(override with `--log-file` or the `HEALTH_LOG_FILE` environment
variable). The log rotates at 1 MiB and keeps three old files
(`health_log.txt.1` to `.3`).

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Everything is below its threshold |
| 1 | A threshold was exceeded; `[WARNING]` lines say which |
| 2 | Usage error, or a metric could not be collected |

The non-zero exit code on warning is deliberate: cron, a systemd timer,
or a monitoring wrapper can alert on it without parsing the output.

## Run it every 5 minutes

Cron example: `scripts/examples/system-health.cron.example`

```cron
*/5 * * * * /opt/relaybeacon/scripts/system_health.sh --log-file /opt/relaybeacon/health_log.txt
```

Or with systemd: copy `scripts/examples/relaybeacon-system-health.service`
and `scripts/examples/relaybeacon-system-health.timer` to
`/etc/systemd/system/`, then:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now relaybeacon-system-health.timer
systemctl list-timers relaybeacon-system-health.timer
```

Adjust the script path in both examples if the repository lives
somewhere other than `/opt/relaybeacon`.
