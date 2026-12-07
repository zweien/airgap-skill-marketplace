#!/usr/bin/env bash
set -euo pipefail

# Merge a full or incremental PyPI wheels archive produced by
# online/sync-pypi-delta.{sh,ps1} into the intranet pypiserver packages directory.
#
# Usage:
#   ./deploy/scripts/import-pypi-delta.sh /path/to/pypi-packages-delta-YYYYMMDD.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
PACKAGES_DIR="${DEPLOY_DIR}/pypi/packages"
ARCHIVE="${1:-}"

if [[ -z "${ARCHIVE}" || ! -f "${ARCHIVE}" ]]; then
  echo "Usage: $0 <path-to-pypi-packages-tar.gz>" >&2
  exit 1
fi

mkdir -p "${PACKAGES_DIR}"

echo "==> Extracting PyPI wheels from ${ARCHIVE} into ${PACKAGES_DIR}..."
tar -xzf "${ARCHIVE}" -C "${PACKAGES_DIR}"
chmod -R a+rX "${PACKAGES_DIR}" 2>/dev/null || true

COUNT="$(find "${PACKAGES_DIR}" -maxdepth 1 -type f \( -name '*.whl' -o -name '*.tar.gz' -o -name '*.zip' \) | wc -l | xargs)"

# Refresh pypiserver index immediately if a running container still uses the cached-dir backend
if command -v docker >/dev/null 2>&1 && [[ -f "${DEPLOY_DIR}/.env" ]]; then
  if docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" ps --status running --services 2>/dev/null | grep -qx "pypiserver"; then
    echo "==> Restarting pypiserver so the Simple index refreshes immediately..."
    docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" restart pypiserver >/dev/null || true
  fi
fi

echo "DONE! Intranet pypiserver now serves ${COUNT} package files from ${PACKAGES_DIR}."
