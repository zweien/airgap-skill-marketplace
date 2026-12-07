#!/usr/bin/env bash
set -euo pipefail

# Ubuntu intranet restore script for backups created by deploy/scripts/backup.sh.
# Verifies SHA256SUMS.txt, stops application containers, restores PostgreSQL +
# skillhub_storage volume (+ optional mirrors), and brings the stack back up.
#
# Usage:
#   ./deploy/scripts/restore.sh /path/to/skillhub-backup-YYYYMMDD-HHMMSS --yes

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
COMPOSE_FILE="${DEPLOY_DIR}/docker-compose.yml"
ENV_FILE="${DEPLOY_DIR}/.env"

BACKUP_DIR="${1:-}"
CONFIRMED=false
shift || true
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes) CONFIRMED=true; shift ;;
    -h|--help) sed -n '3,10p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "${BACKUP_DIR}" || ! -d "${BACKUP_DIR}" ]]; then
  echo "Usage: $0 <path-to-skillhub-backup-dir> --yes" >&2
  exit 1
fi

if [[ "${CONFIRMED}" != "true" ]]; then
  echo "ERROR: restore overwrites PostgreSQL data and SkillHub storage volume." >&2
  echo "Re-run with --yes to confirm." >&2
  exit 1
fi

if [[ -f "${BACKUP_DIR}/SHA256SUMS.txt" ]]; then
  echo "==> [1/6] Verifying backup checksums..."
  (cd "${BACKUP_DIR}" && sha256sum -c SHA256SUMS.txt)
fi

if [[ ! -f "${ENV_FILE}" && -f "${BACKUP_DIR}/deploy-configs.tar.gz" ]]; then
  echo "==> Restoring missing deploy/.env and configs from backup..."
  tar -xzf "${BACKUP_DIR}/deploy-configs.tar.gz" -C "${DEPLOY_DIR}"
fi

# shellcheck disable=SC1090
set -a && source <(tr -d '\r' < "${ENV_FILE}") && set +a
POSTGRES_DB="${POSTGRES_DB:-skillhub}"
POSTGRES_USER="${POSTGRES_USER:-skillhub}"
POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16-alpine}"

compose() {
  docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" "$@"
}

echo "==> [2/6] Stopping application containers while keeping PostgreSQL running..."
compose up -d --wait postgres
compose stop web server skill-scanner || true

PG_DUMP="$(find "${BACKUP_DIR}" -maxdepth 1 -name 'postgres-*.sql.gz' | head -n 1)"
if [[ -z "${PG_DUMP}" ]]; then
  echo "ERROR: postgres-*.sql.gz not found in ${BACKUP_DIR}" >&2
  exit 1
fi

echo "==> [3/6] Restoring PostgreSQL database (${POSTGRES_DB})..."
gzip -dc "${PG_DUMP}" | compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" >/dev/null

STORAGE_ARCHIVE="${BACKUP_DIR}/skillhub-storage.tar.gz"
if [[ -f "${STORAGE_ARCHIVE}" ]]; then
  echo "==> [4/6] Restoring SkillHub Local FS storage volume..."
  # Ensure server container/volume exists so we can resolve the exact volume name
  compose create server >/dev/null 2>&1 || true
  STORAGE_VOL="$(compose ps -aq server | xargs -r docker inspect --format '{{range .Mounts}}{{if eq .Destination "/var/lib/skillhub/storage"}}{{.Name}}{{end}}{{end}}')"
  if [[ -z "${STORAGE_VOL}" ]]; then
    echo "ERROR: could not resolve skillhub_storage Docker volume" >&2
    exit 1
  fi
  docker run --rm \
    -v "${STORAGE_VOL}:/target" \
    -v "${BACKUP_DIR}:/backup:ro" \
    "${POSTGRES_IMAGE}" \
    sh -c 'rm -rf /target/* /target/.[!.]* /target/..?* && tar -xzf /backup/skillhub-storage.tar.gz -C /target && chown -R 100:101 /target'
fi

echo "==> [5/6] Restoring mirror archives if present in backup..."
if [[ -f "${BACKUP_DIR}/verdaccio-storage.tar.gz" ]]; then
  "${DEPLOY_DIR}/scripts/import-npm-delta.sh" "${BACKUP_DIR}/verdaccio-storage.tar.gz"
fi
if [[ -f "${BACKUP_DIR}/pypi-packages.tar.gz" ]]; then
  "${DEPLOY_DIR}/scripts/import-pypi-delta.sh" "${BACKUP_DIR}/pypi-packages.tar.gz"
fi

echo "==> [6/6] Starting full SkillHub stack and waiting for health checks..."
compose up -d --wait

echo ""
echo "DONE! Restore completed cleanly from ${BACKUP_DIR}."
compose ps
