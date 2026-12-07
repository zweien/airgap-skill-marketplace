#!/usr/bin/env bash
set -euo pipefail

# Import an Offline Bundle produced by online/export-bundle.sh onto the intranet host:
#   1. Verifies SHA256SUMS.txt (if present)
#   2. Loads all Docker images from docker-images-*.tar.gz
#   3. Imports initial Verdaccio storage archive (if present)
#   4. Initializes deploy/.env with a generated random cookie secret (if missing)
#
# Usage:
#   ./deploy/scripts/import-bundle.sh /path/to/skillhub-offline-bundle-v0.2.29

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
BUNDLE_DIR="${1:-}"

if [[ -z "${BUNDLE_DIR}" || ! -d "${BUNDLE_DIR}" ]]; then
  echo "Usage: $0 <path-to-offline-bundle-dir>" >&2
  exit 1
fi

if [[ -f "${BUNDLE_DIR}/SHA256SUMS.txt" ]]; then
  echo "==> [1/5] Verifying bundle checksums..."
  (
    cd "${BUNDLE_DIR}"
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum -c SHA256SUMS.txt
    elif command -v shasum >/dev/null 2>&1; then
      shasum -a 256 -c SHA256SUMS.txt
    fi
  )
else
  echo "==> [1/5] No SHA256SUMS.txt found; skipping checksum verification."
fi

IMAGES_TAR="$(find "${BUNDLE_DIR}" -maxdepth 1 -name 'docker-images-*.tar.gz' | head -n 1)"
if [[ -z "${IMAGES_TAR}" ]]; then
  echo "ERROR: docker-images-*.tar.gz not found in ${BUNDLE_DIR}" >&2
  exit 1
fi

echo "==> [2/5] Loading Docker images from ${IMAGES_TAR}..."
gzip -dc "${IMAGES_TAR}" | docker load

VERDACCIO_TAR="${BUNDLE_DIR}/verdaccio-storage-full.tar.gz"
if [[ -f "${VERDACCIO_TAR}" ]]; then
  echo "==> [3/5] Importing initial Verdaccio npm Artifact Mirror storage..."
  "${DEPLOY_DIR}/scripts/import-npm-delta.sh" "${VERDACCIO_TAR}"
else
  echo "==> [3/5] No verdaccio-storage-full.tar.gz found; skipping npm mirror import."
fi

PYPI_TAR="${BUNDLE_DIR}/pypi-packages-full.tar.gz"
if [[ -f "${PYPI_TAR}" ]]; then
  echo "==> [4/5] Importing initial pypiserver Python wheels..."
  "${DEPLOY_DIR}/scripts/import-pypi-delta.sh" "${PYPI_TAR}"
else
  echo "==> [4/5] No pypi-packages-full.tar.gz found; skipping PyPI mirror import."
fi

ENV_FILE="${DEPLOY_DIR}/.env"
if [[ ! -f "${ENV_FILE}" ]]; then
  echo "==> [5/5] Creating ${ENV_FILE} from .env.example..."
  tr -d '\r' < "${DEPLOY_DIR}/.env.example" > "${ENV_FILE}"
  if command -v openssl >/dev/null 2>&1; then
    RAND_SECRET="$(openssl rand -hex 32)"
  else
    RAND_SECRET="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
  sed -i.bak "s|replace-with-random-download-secret-32-bytes|${RAND_SECRET}|g" "${ENV_FILE}"
  rm -f "${ENV_FILE}.bak"
  echo "    Generated SKILLHUB_DOWNLOAD_ANON_COOKIE_SECRET automatically."
else
  echo "==> [5/5] Keeping existing ${ENV_FILE}."
fi

echo ""
echo "Import complete! Next steps:"
echo "  1. Edit deploy/.env (SKILLHUB_PUBLIC_BASE_URL, POSTGRES_PASSWORD, SKILL_SCANNER_LLM_*)"
echo "  2. Copy deploy/oidc.env.example -> deploy/oidc.env and fill in Authentik OIDC credentials"
echo "  3. (Optional) If using a private CA, place deploy/certs/internal-ca.crt and run ./deploy/scripts/build-truststore.sh"
echo "  4. Start stack: docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d"
