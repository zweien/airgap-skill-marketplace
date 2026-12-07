#!/usr/bin/env bash
set -euo pipefail

# Build a complete air-gapped Offline Bundle on an internet-connected machine:
#   1. Pulls pinned Docker images for iflytek/skillhub + Verdaccio and saves them to a tar.gz
#   2. Harvests npm packages listed in online/npm-packages.txt via staging Verdaccio
#   3. Writes a manifest + SHA256 checksums into dist/skillhub-offline-bundle-<version>/
#
# Usage:
#   SKILLHUB_VERSION=v0.2.29 ./online/export-bundle.sh
#   IMAGE_PLATFORM=linux/amd64 ./online/export-bundle.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILLHUB_VERSION="${SKILLHUB_VERSION:-v0.2.29}"
POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16-alpine}"
REDIS_IMAGE="${REDIS_IMAGE:-redis:7-alpine}"
VERDACCIO_IMAGE="${VERDACCIO_IMAGE:-verdaccio/verdaccio:6}"
PYPISERVER_IMAGE="${PYPISERVER_IMAGE:-pypiserver/pypiserver:v2.3.2}"
IMAGE_PLATFORM="${IMAGE_PLATFORM:-linux/amd64}"

SKILLHUB_SERVER_IMAGE="${SKILLHUB_SERVER_IMAGE:-ghcr.io/iflytek/skillhub-server}:${SKILLHUB_VERSION}"
SKILLHUB_WEB_IMAGE="${SKILLHUB_WEB_IMAGE:-ghcr.io/iflytek/skillhub-web}:${SKILLHUB_VERSION}"
SKILLHUB_SCANNER_IMAGE="${SKILLHUB_SCANNER_IMAGE:-ghcr.io/iflytek/skillhub-scanner}:${SKILLHUB_VERSION}"

BUNDLE_NAME="skillhub-offline-bundle-${SKILLHUB_VERSION}"
OUT_DIR="${ROOT_DIR}/dist/${BUNDLE_NAME}"

IMAGES=(
  "${SKILLHUB_SERVER_IMAGE}"
  "${SKILLHUB_WEB_IMAGE}"
  "${SKILLHUB_SCANNER_IMAGE}"
  "${POSTGRES_IMAGE}"
  "${REDIS_IMAGE}"
  "${VERDACCIO_IMAGE}"
  "${PYPISERVER_IMAGE}"
)

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "ERROR: required command '$1' not found in PATH" >&2
    exit 1
  fi
}

require_cmd docker
require_cmd tar

mkdir -p "${OUT_DIR}"

echo "==> [1/5] Pulling Docker images (platform=${IMAGE_PLATFORM})..."
for img in "${IMAGES[@]}"; do
  echo "    docker pull --platform ${IMAGE_PLATFORM} ${img}"
  docker pull --platform "${IMAGE_PLATFORM}" "${img}"
done

IMAGES_TAR="${OUT_DIR}/docker-images-${SKILLHUB_VERSION}.tar.gz"
echo "==> [2/5] Saving Docker images to ${IMAGES_TAR}..."
docker save "${IMAGES[@]}" | gzip -1 > "${IMAGES_TAR}"

echo "==> [3/5] Harvesting initial npm packages into Verdaccio staging storage..."
"${ROOT_DIR}/online/sync-npm-delta.sh" --full --output "${OUT_DIR}/verdaccio-storage-full.tar.gz"

echo "==> [4/5] Harvesting initial Python wheels into PyPI staging storage..."
"${ROOT_DIR}/online/sync-pypi-delta.sh" --full --output "${OUT_DIR}/pypi-packages-full.tar.gz"

echo "==> [5/5] Copying repo deploy/client/skills assets and writing manifest..."
tar \
  --exclude='deploy/.env' \
  --exclude='deploy/oidc.env' \
  --exclude='deploy/*.bak*' \
  --exclude='deploy/scripts/*.bak*' \
  --exclude='deploy/certs/*.crt' \
  --exclude='deploy/certs/*.pem' \
  --exclude='deploy/certs/cacerts' \
  --exclude='deploy/verdaccio/storage/*' \
  --exclude='deploy/pypi/packages/*' \
  -czf "${OUT_DIR}/skill-marketplace-files.tar.gz" \
  -C "${ROOT_DIR}" \
  README.md \
  README.zh-CN.md \
  CHANGELOG.md \
  VERSION \
  LICENSE \
  GLOSSARY.md \
  docs \
  deploy \
  client \
  skills

cat > "${OUT_DIR}/MANIFEST.txt" <<EOF
bundle=${BUNDLE_NAME}
created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
skillhub_version=${SKILLHUB_VERSION}
platform=${IMAGE_PLATFORM}
images:
$(printf '  - %s\n' "${IMAGES[@]}")
EOF

(
  cd "${OUT_DIR}"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum ./*.tar.gz MANIFEST.txt > SHA256SUMS.txt
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 ./*.tar.gz MANIFEST.txt > SHA256SUMS.txt
  fi
)

echo ""
echo "DONE! Offline Bundle created at:"
echo "  ${OUT_DIR}"
ls -lh "${OUT_DIR}"
