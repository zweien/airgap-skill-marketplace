#!/usr/bin/env bash
set -euo pipefail

# Merge a full or incremental Verdaccio storage archive produced by
# online/sync-npm-delta.sh (or .ps1) into the intranet Verdaccio storage volume
# and restart the Verdaccio container cleanly if running.
#
# Usage:
#   ./deploy/scripts/import-npm-delta.sh /path/to/verdaccio-storage-delta-YYYYMMDD.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
STORAGE_DIR="${DEPLOY_DIR}/verdaccio/storage"
ARCHIVE="${1:-}"

if [[ -z "${ARCHIVE}" || ! -f "${ARCHIVE}" ]]; then
  echo "Usage: $0 <path-to-verdaccio-storage-tar.gz>" >&2
  exit 1
fi

mkdir -p "${STORAGE_DIR}"

# Check whether verdaccio container is currently running under this compose project
VERDACCIO_RUNNING=false
if command -v docker >/dev/null 2>&1 && [[ -f "${DEPLOY_DIR}/.env" ]]; then
  if docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" ps --status running --services 2>/dev/null | grep -qx "verdaccio"; then
    VERDACCIO_RUNNING=true
  fi
fi

if [[ "${VERDACCIO_RUNNING}" == "true" ]]; then
  echo "==> Stopping intranet Verdaccio briefly for atomic storage merge..."
  docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" stop verdaccio
fi

echo "==> Extracting ${ARCHIVE} into ${STORAGE_DIR}..."
# Never overwrite intranet htpasswd if the archive happens to include one.
tar -xzf "${ARCHIVE}" -C "${STORAGE_DIR}" --exclude='./htpasswd' --exclude='htpasswd'

# Verdaccio container runs as uid 10001:65533; ensure readability/writability.
chmod -R a+rX "${STORAGE_DIR}" 2>/dev/null || true
chown -R 10001:65533 "${STORAGE_DIR}" 2>/dev/null || true

if [[ "${VERDACCIO_RUNNING}" == "true" ]]; then
  echo "==> Restarting intranet Verdaccio..."
  docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" start verdaccio
fi

echo "DONE! Intranet Verdaccio storage updated at ${STORAGE_DIR}."
