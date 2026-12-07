#!/usr/bin/env bash
set -euo pipefail

# Ubuntu intranet backup script for SkillHub + Verdaccio + pypiserver.
# Backs up:
#   1. PostgreSQL logical dump (pg_dump --clean --if-exists)
#   2. SkillHub Local FS storage Docker volume (skillhub_storage)
#   3. Intranet Verdaccio storage + pypiserver wheels (optional via --include-mirrors)
#   4. Runtime config files (deploy/.env, deploy/oidc.env, deploy/certs/)
#   5. SHA256SUMS.txt + rolling retention cleanup
#
# Usage:
#   ./deploy/scripts/backup.sh
#   BACKUP_ROOT=/var/backups/skillhub RETENTION_DAYS=30 ./deploy/scripts/backup.sh --include-mirrors
#
# Suggested Ubuntu crontab (daily at 02:30):
#   30 2 * * * /opt/airgap-skill-marketplace/deploy/scripts/backup.sh >> /var/log/skillhub-backup.log 2>&1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
COMPOSE_FILE="${DEPLOY_DIR}/docker-compose.yml"
ENV_FILE="${DEPLOY_DIR}/.env"
BACKUP_ROOT="${BACKUP_ROOT:-${ROOT_DIR}/backups}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
INCLUDE_MIRRORS=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --include-mirrors) INCLUDE_MIRRORS=true; shift ;;
    --backup-root) BACKUP_ROOT="$2"; shift 2 ;;
    --retention-days) RETENTION_DAYS="$2"; shift 2 ;;
    -h|--help) sed -n '3,16p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERROR: ${ENV_FILE} not found. Run import-bundle.sh first." >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a && source <(tr -d '\r' < "${ENV_FILE}") && set +a

POSTGRES_DB="${POSTGRES_DB:-skillhub}"
POSTGRES_USER="${POSTGRES_USER:-skillhub}"
SKILLHUB_VERSION="${SKILLHUB_VERSION:-v0.2.29}"
POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16-alpine}"

TIMESTAMP="$(date -u +"%Y%m%d-%H%M%S")"
OUT_DIR="${BACKUP_ROOT}/skillhub-backup-${TIMESTAMP}"
mkdir -p "${OUT_DIR}"

compose() {
  docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" "$@"
}

echo "==> [1/4] Dumping PostgreSQL database (${POSTGRES_DB})..."
compose exec -T postgres pg_dump \
  -U "${POSTGRES_USER}" \
  -d "${POSTGRES_DB}" \
  --clean --if-exists --no-owner --no-privileges \
  | gzip -6 > "${OUT_DIR}/postgres-${POSTGRES_DB}.sql.gz"

echo "==> [2/4] Archiving SkillHub Local FS volume (skillhub_storage)..."
STORAGE_VOL="$(compose ps -q server | xargs -r docker inspect --format '{{range .Mounts}}{{if eq .Destination "/var/lib/skillhub/storage"}}{{.Name}}{{end}}{{end}}')"
if [[ -z "${STORAGE_VOL}" ]]; then
  echo "ERROR: could not resolve Docker volume mounted at /var/lib/skillhub/storage" >&2
  exit 1
fi
docker run --rm \
  -v "${STORAGE_VOL}:/source:ro" \
  -v "${OUT_DIR}:/backup" \
  "${POSTGRES_IMAGE}" \
  tar -czf /backup/skillhub-storage.tar.gz -C /source .

echo "==> [3/4] Backing up runtime configs (.env, oidc.env, certs)..."
CFG_ITEMS=()
[[ -f "${DEPLOY_DIR}/.env" ]] && CFG_ITEMS+=(".env")
[[ -f "${DEPLOY_DIR}/oidc.env" ]] && CFG_ITEMS+=("oidc.env")
[[ -d "${DEPLOY_DIR}/certs" ]] && CFG_ITEMS+=("certs")
[[ -f "${DEPLOY_DIR}/verdaccio/config.yaml" ]] && CFG_ITEMS+=("verdaccio/config.yaml")
tar -czf "${OUT_DIR}/deploy-configs.tar.gz" -C "${DEPLOY_DIR}" "${CFG_ITEMS[@]}"

if [[ "${INCLUDE_MIRRORS}" == "true" ]]; then
  echo "==> [3b] Backing up Verdaccio & pypiserver mirror directories..."
  if [[ -d "${DEPLOY_DIR}/verdaccio/storage" ]]; then
    tar -czf "${OUT_DIR}/verdaccio-storage.tar.gz" -C "${DEPLOY_DIR}/verdaccio/storage" .
  fi
  if [[ -d "${DEPLOY_DIR}/pypi/packages" ]]; then
    tar -czf "${OUT_DIR}/pypi-packages.tar.gz" -C "${DEPLOY_DIR}/pypi/packages" .
  fi
fi

echo "==> [4/4] Writing manifest, SHA256 checksums, and pruning backups older than ${RETENTION_DAYS} days..."
cat > "${OUT_DIR}/BACKUP-MANIFEST.txt" <<EOF
created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
skillhub_version=${SKILLHUB_VERSION}
postgres_db=${POSTGRES_DB}
storage_volume=${STORAGE_VOL}
include_mirrors=${INCLUDE_MIRRORS}
EOF

(
  cd "${OUT_DIR}"
  sha256sum ./*.gz BACKUP-MANIFEST.txt > SHA256SUMS.txt
)

if [[ "${RETENTION_DAYS}" =~ ^[0-9]+$ ]] && [[ "${RETENTION_DAYS}" -gt 0 ]]; then
  find "${BACKUP_ROOT}" -maxdepth 1 -type d -name 'skillhub-backup-*' -mtime "+${RETENTION_DAYS}" -exec rm -rf {} +
fi

echo ""
echo "DONE! Backup completed at: ${OUT_DIR}"
ls -lh "${OUT_DIR}"
