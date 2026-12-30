#!/usr/bin/env bash
# Deploy a RelayBeacon image on the EC2 instance and roll back on failure.
#
# Usage:
#   deploy-on-ec2.sh ghcr.io/showrav13/relaybeacon:sha-<commit>
#   deploy-on-ec2.sh sha-<commit>
#
# The instance keeps its Compose file and .env in /opt/relaybeacon.
# Only the IMAGE_TAG line of .env is changed here; every other setting
# (including the webhook secret) is preserved. The previous tag is kept
# in .previous-tag so a failed health check can roll back automatically.
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/relaybeacon}"
IMAGE_REPO="${IMAGE_REPO:-ghcr.io/showrav13/relaybeacon}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8080/health}"
ENV_FILE="${APP_DIR}/.env"
PREVIOUS_TAG_FILE="${APP_DIR}/.previous-tag"

log() {
  printf '[deploy] %s\n' "$*"
}

die() {
  printf '[deploy] ERROR: %s\n' "$*" >&2
  exit 1
}

if [[ $# -ne 1 ]]; then
  die "usage: $0 <image-ref-or-tag>"
fi

# Accept either a full image reference or a bare tag.
if [[ "$1" == *":"* ]]; then
  IMAGE_REPO="${1%:*}"
  NEW_TAG="${1##*:}"
else
  NEW_TAG="$1"
fi

if [[ ! "$NEW_TAG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
  die "invalid image tag: ${NEW_TAG}"
fi

[[ -d "$APP_DIR" ]] || die "app directory not found: ${APP_DIR}"
[[ -f "${APP_DIR}/docker-compose.yml" ]] || die "docker-compose.yml not found in ${APP_DIR}"
[[ -f "$ENV_FILE" ]] || die ".env not found in ${APP_DIR}"

cd "$APP_DIR"

current_tag() {
  grep -E '^IMAGE_TAG=' "$ENV_FILE" | tail -n 1 | cut -d= -f2- || true
}

set_image_tag() {
  local tag="$1"
  local tmp
  tmp="$(mktemp "${APP_DIR}/.env.tmp.XXXXXX")"
  grep -v -E '^IMAGE_TAG=' "$ENV_FILE" > "$tmp" || true
  printf 'IMAGE_TAG=%s\n' "$tag" >> "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ENV_FILE"
}

wait_for_health() {
  local attempt
  for attempt in $(seq 1 30); do
    if curl -fsS --max-time 5 "$HEALTH_URL" > /dev/null 2>&1; then
      log "health check passed on attempt ${attempt}"
      return 0
    fi
    sleep 2
  done
  return 1
}

deploy_tag() {
  local tag="$1"
  log "deploying ${IMAGE_REPO}:${tag}"
  set_image_tag "$tag"
  docker compose config -q
  docker compose pull app
  docker compose up -d app
  wait_for_health
}

PREVIOUS_TAG="$(current_tag)"
if [[ -n "$PREVIOUS_TAG" ]]; then
  printf '%s\n' "$PREVIOUS_TAG" > "$PREVIOUS_TAG_FILE"
  log "previous tag recorded: ${PREVIOUS_TAG}"
else
  log "no previous tag recorded (first deploy)"
fi

if deploy_tag "$NEW_TAG"; then
  log "deploy succeeded: ${IMAGE_REPO}:${NEW_TAG}"
  docker compose ps
  exit 0
fi

log "deploy of ${NEW_TAG} failed the health check"
if [[ -n "$PREVIOUS_TAG" && "$PREVIOUS_TAG" != "$NEW_TAG" ]]; then
  log "rolling back to previous tag: ${PREVIOUS_TAG}"
  if deploy_tag "$PREVIOUS_TAG"; then
    log "rollback succeeded; previous version is serving again"
  else
    log "rollback also failed the health check; manual investigation needed"
    docker compose ps || true
    docker compose logs --tail 50 app || true
  fi
else
  log "no previous tag available for rollback"
  docker compose ps || true
  docker compose logs --tail 50 app || true
fi
exit 1
