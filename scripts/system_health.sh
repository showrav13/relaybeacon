#!/usr/bin/env bash
# system_health.sh - small host health check for RelayBeacon hosts.
#
# Reports CPU, memory, disk usage for every filesystem, load average and
# the top 5 processes by memory. Appends a timestamped summary line to a
# log file (with rotation), can emit JSON, and uses exit codes so cron or
# a systemd timer can alert on problems:
#   0 = everything below thresholds
#   1 = at least one threshold exceeded ([WARNING] lines explain which)
#   2 = usage error or a metric could not be collected
set -euo pipefail

CPU_THRESHOLD=80
MEM_THRESHOLD=80
DISK_THRESHOLD=90
JSON_OUTPUT=0
LOG_FILE="${HEALTH_LOG_FILE:-health_log.txt}"
MAX_LOG_BYTES=1048576

usage() {
  cat <<'EOF'
Usage: system_health.sh [options]

Options:
  --json                    Print the report as JSON instead of text.
  --cpu-threshold <pct>     Warn when CPU usage exceeds this percent (default: 80).
  --mem-threshold <pct>     Warn when memory usage exceeds this percent (default: 80).
  --disk-threshold <pct>    Warn when any filesystem exceeds this percent (default: 90).
  --log-file <path>         Log file to append to (default: health_log.txt,
                            or $HEALTH_LOG_FILE when set).
  -h, --help                Show this help and exit.

Exit codes: 0 = ok, 1 = threshold exceeded, 2 = usage/collection error.
EOF
}

die_usage() {
  printf 'Error: %s\n\n' "$1" >&2
  usage >&2
  exit 2
}

is_number() {
  [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --json)
      JSON_OUTPUT=1
      shift
      ;;
    --cpu-threshold)
      [[ $# -ge 2 ]] || die_usage "--cpu-threshold needs a value"
      is_number "$2" || die_usage "invalid --cpu-threshold: $2"
      CPU_THRESHOLD="$2"
      shift 2
      ;;
    --mem-threshold)
      [[ $# -ge 2 ]] || die_usage "--mem-threshold needs a value"
      is_number "$2" || die_usage "invalid --mem-threshold: $2"
      MEM_THRESHOLD="$2"
      shift 2
      ;;
    --disk-threshold)
      [[ $# -ge 2 ]] || die_usage "--disk-threshold needs a value"
      is_number "$2" || die_usage "invalid --disk-threshold: $2"
      DISK_THRESHOLD="$2"
      shift 2
      ;;
    --log-file)
      [[ $# -ge 2 ]] || die_usage "--log-file needs a value"
      LOG_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die_usage "unknown option: $1"
      ;;
  esac
done

for threshold in "$CPU_THRESHOLD" "$MEM_THRESHOLD" "$DISK_THRESHOLD"; do
  awk -v value="$threshold" 'BEGIN { exit !(value >= 0 && value <= 100) }' \
    || die_usage "thresholds must be between 0 and 100: $threshold"
done

[[ -r /proc/stat && -r /proc/meminfo && -r /proc/loadavg ]] \
  || { printf 'Error: /proc is not readable; this script needs Linux.\n' >&2; exit 2; }

TIMESTAMP="$(date '+%Y-%m-%dT%H:%M:%S%z')"
WARNINGS=()

# --- CPU: compare two /proc/stat samples one second apart. ---
read_cpu_times() {
  awk '/^cpu / { idle = $5 + $6; total = 0; for (i = 2; i <= NF; i++) total += $i; print idle, total }' /proc/stat
}
read -r cpu_idle_before cpu_total_before <<< "$(read_cpu_times)"
sleep 1
read -r cpu_idle_after cpu_total_after <<< "$(read_cpu_times)"
CPU_PERCENT="$(awk -v idle_before="$cpu_idle_before" -v total_before="$cpu_total_before" \
  -v idle_after="$cpu_idle_after" -v total_after="$cpu_total_after" '
  BEGIN {
    total_diff = total_after - total_before
    idle_diff = idle_after - idle_before
    if (total_diff <= 0) { print "0.00"; exit }
    printf "%.2f", (1 - idle_diff / total_diff) * 100
  }')"

# --- Memory: used = total - available. ---
MEM_PERCENT="$(awk '
  /^MemTotal:/ { total = $2 }
  /^MemAvailable:/ { available = $2 }
  END {
    if (total <= 0) { print "0.00"; exit }
    printf "%.2f", (total - available) / total * 100
  }' /proc/meminfo)"
MEM_TOTAL_MB="$(awk '/^MemTotal:/ { printf "%d", $2 / 1024 }' /proc/meminfo)"
MEM_AVAILABLE_MB="$(awk '/^MemAvailable:/ { printf "%d", $2 / 1024 }' /proc/meminfo)"

# --- Load average. ---
read -r LOAD_1 LOAD_5 LOAD_15 _ < /proc/loadavg

# --- Disk: every filesystem df reports. ---
DISK_LINES=()
while IFS= read -r line; do
  # Skip single-file bind mounts (for example /etc/hosts in containers);
  # real filesystem mount points are directories.
  [[ -d "${line#* }" ]] || continue
  DISK_LINES+=("$line")
done < <(df -P | awk 'NR > 1 { key = $1 FS $2 FS $3; if (seen[key]++) next; capacity = $5; sub(/%/, "", capacity); print capacity, $6 }')
[[ ${#DISK_LINES[@]} -gt 0 ]] || { printf 'Error: could not read disk usage.\n' >&2; exit 2; }

# --- Top 5 processes by memory. ---
TOP_LINES=()
while IFS= read -r line; do
  TOP_LINES+=("$line")
done < <(ps -eo pid=,comm=,%mem=,rss= --sort=-%mem | head -n 5)
[[ ${#TOP_LINES[@]} -gt 0 ]] || { printf 'Error: could not read process list.\n' >&2; exit 2; }

exceeds() {
  awk -v value="$1" -v threshold="$2" 'BEGIN { exit !(value > threshold) }'
}

if exceeds "$CPU_PERCENT" "$CPU_THRESHOLD"; then
  WARNINGS+=("CPU usage ${CPU_PERCENT}% exceeds threshold ${CPU_THRESHOLD}%")
fi
if exceeds "$MEM_PERCENT" "$MEM_THRESHOLD"; then
  WARNINGS+=("Memory usage ${MEM_PERCENT}% exceeds threshold ${MEM_THRESHOLD}%")
fi
for disk_line in "${DISK_LINES[@]}"; do
  disk_percent="${disk_line%% *}"
  disk_mount="${disk_line#* }"
  if exceeds "$disk_percent" "$DISK_THRESHOLD"; then
    WARNINGS+=("Disk usage on ${disk_mount} is ${disk_percent}% (threshold ${DISK_THRESHOLD}%)")
  fi
done

# --- Log file with simple rotation (keep 3 old files, rotate at 1 MiB). ---
rotate_log() {
  local log_file="$1"
  [[ -f "$log_file" ]] || return 0
  local size
  size="$(stat -c %s "$log_file" 2>/dev/null || stat -f %z "$log_file")"
  if [[ "$size" -ge "$MAX_LOG_BYTES" ]]; then
    rm -f "${log_file}.3"
    [[ -f "${log_file}.2" ]] && mv "${log_file}.2" "${log_file}.3"
    [[ -f "${log_file}.1" ]] && mv "${log_file}.1" "${log_file}.2"
    mv "$log_file" "${log_file}.1"
  fi
}

STATUS="ok"
EXIT_CODE=0
if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  STATUS="warning"
  EXIT_CODE=1
fi

rotate_log "$LOG_FILE"
{
  printf '%s status=%s cpu=%s%% mem=%s%% load=%s,%s,%s warnings=%d\n' \
    "$TIMESTAMP" "$STATUS" "$CPU_PERCENT" "$MEM_PERCENT" \
    "$LOAD_1" "$LOAD_5" "$LOAD_15" "${#WARNINGS[@]}"
  for warning in "${WARNINGS[@]}"; do
    printf '%s [WARNING] %s\n' "$TIMESTAMP" "$warning"
  done
} >> "$LOG_FILE"

json_escape() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "$value"
}

if [[ "$JSON_OUTPUT" -eq 1 ]]; then
  printf '{\n'
  printf '  "timestamp": "%s",\n' "$TIMESTAMP"
  printf '  "status": "%s",\n' "$STATUS"
  printf '  "cpu_percent": %s,\n' "$CPU_PERCENT"
  printf '  "memory_percent": %s,\n' "$MEM_PERCENT"
  printf '  "memory_total_mb": %s,\n' "$MEM_TOTAL_MB"
  printf '  "memory_available_mb": %s,\n' "$MEM_AVAILABLE_MB"
  printf '  "load_average": {"1m": %s, "5m": %s, "15m": %s},\n' "$LOAD_1" "$LOAD_5" "$LOAD_15"
  printf '  "disks": ['
  first=1
  for disk_line in "${DISK_LINES[@]}"; do
    disk_percent="${disk_line%% *}"
    disk_mount="${disk_line#* }"
    [[ "$first" -eq 1 ]] || printf ','
    first=0
    printf '{"mount": "%s", "used_percent": %s}' "$(json_escape "$disk_mount")" "$disk_percent"
  done
  printf '],\n'
  printf '  "top_processes_by_memory": ['
  first=1
  for top_line in "${TOP_LINES[@]}"; do
    read -r pid comm mem_pct rss_kb <<< "$top_line"
    [[ "$first" -eq 1 ]] || printf ','
    first=0
    printf '{"pid": %s, "command": "%s", "memory_percent": %s, "rss_kb": %s}' \
      "$pid" "$(json_escape "$comm")" "$mem_pct" "$rss_kb"
  done
  printf '],\n'
  printf '  "warnings": ['
  first=1
  for warning in "${WARNINGS[@]}"; do
    [[ "$first" -eq 1 ]] || printf ','
    first=0
    printf '"%s"' "$(json_escape "$warning")"
  done
  printf ']\n'
  printf '}\n'
else
  printf 'System health at %s\n' "$TIMESTAMP"
  printf 'CPU usage:    %s%% (threshold %s%%)\n' "$CPU_PERCENT" "$CPU_THRESHOLD"
  printf 'Memory usage: %s%% of %s MB (threshold %s%%, %s MB available)\n' \
    "$MEM_PERCENT" "$MEM_TOTAL_MB" "$MEM_THRESHOLD" "$MEM_AVAILABLE_MB"
  printf 'Load average: %s (1m), %s (5m), %s (15m)\n' "$LOAD_1" "$LOAD_5" "$LOAD_15"
  printf 'Disk usage:\n'
  for disk_line in "${DISK_LINES[@]}"; do
    printf '  %s%%  %s\n' "${disk_line%% *}" "${disk_line#* }"
  done
  printf 'Top 5 processes by memory (PID, command, %%MEM, RSS KB):\n'
  for top_line in "${TOP_LINES[@]}"; do
    printf '  %s\n' "$top_line"
  done
  for warning in "${WARNINGS[@]}"; do
    printf '[WARNING] %s\n' "$warning"
  done
  if [[ "$STATUS" == "ok" ]]; then
    printf 'Status: OK\n'
  else
    printf 'Status: WARNING (%d threshold(s) exceeded)\n' "${#WARNINGS[@]}"
  fi
fi

exit "$EXIT_CODE"
