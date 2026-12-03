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
echo "DONE! Intranet pypiserver now serves ${COUNT} package files from ${PACKAGES_DIR}."
