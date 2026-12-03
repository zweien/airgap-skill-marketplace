#!/usr/bin/env bash
set -euo pipefail

# Harvest npm packages on an internet-connected machine using a persistent
# staging Verdaccio storage directory, and export either:
#   - an incremental delta archive (default): every package folder modified since
#     the last sync marker (including its full package.json metadata + new .tgz)
#   - a full archive (--full): the entire staging storage directory
#
# Usage:
#   ./online/sync-npm-delta.sh                                # harvest online/npm-packages.txt & export delta
#   ./online/sync-npm-delta.sh --pkg "@scope/foo@1.2.3"       # harvest extra package(s) & export delta
#   ./online/sync-npm-delta.sh --full --output dist/full.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGING_DIR="${ROOT_DIR}/online/.staging-storage"
STATE_DIR="${ROOT_DIR}/online/.sync-state"
MARKER_FILE="${STATE_DIR}/last-sync.marker"
PKG_LIST_FILE="${ROOT_DIR}/online/npm-packages.txt"
STAGING_CONF="${ROOT_DIR}/online/verdaccio-staging.yaml"
VERDACCIO_IMAGE="${VERDACCIO_IMAGE:-verdaccio/verdaccio:6}"
STAGING_PORT="${STAGING_PORT:-48731}"
CONTAINER_NAME="skill-marketplace-verdaccio-staging-$$"

FULL_MODE=false
OUTPUT_PATH=""
EXTRA_PKGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full)
      FULL_MODE=true
      shift
      ;;
    --output)
      OUTPUT_PATH="$2"
      shift 2
      ;;
    --pkg)
      EXTRA_PKGS+=("$2")
      shift 2
      ;;
    --packages-file)
      PKG_LIST_FILE="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '3,16p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

for cmd in docker npm tar; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH" >&2
    exit 1
  fi
done

mkdir -p "${STAGING_DIR}" "${STATE_DIR}" "${ROOT_DIR}/dist"

# Build package list from file + --pkg flags
PKGS=()
if [[ -f "${PKG_LIST_FILE}" ]]; then
  while IFS= read -r line; do
    line="${line%%#*}"
    line="$(echo "${line}" | xargs)"
    [[ -n "${line}" ]] && PKGS+=("${line}")
  done < "${PKG_LIST_FILE}"
fi
if [[ ${#EXTRA_PKGS[@]} -gt 0 ]]; then
  PKGS+=("${EXTRA_PKGS[@]}")
fi

if [[ ${#PKGS[@]} -eq 0 ]]; then
  echo "ERROR: no npm packages specified (check ${PKG_LIST_FILE} or pass --pkg)" >&2
  exit 1
fi

TMP_WORK="$(mktemp -d)"
cleanup() {
  docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  rm -rf "${TMP_WORK}"
}
trap cleanup EXIT

# Record sync start timestamp before harvesting so every newly touched/added
# file is strictly newer than NEXT_MARKER's predecessor.
PREV_MARKER_EXISTS=false
if [[ -f "${MARKER_FILE}" ]]; then
  PREV_MARKER_EXISTS=true
fi
RUN_MARKER="${TMP_WORK}/run.marker"
touch "${RUN_MARKER}"

echo "==> Starting staging Verdaccio on http://127.0.0.1:${STAGING_PORT}..."
# Verdaccio container runs as uid 10001 by default; ensure staging dir is writable.
chmod -R a+rwX "${STAGING_DIR}" 2>/dev/null || true

docker run -d --rm \
  --name "${CONTAINER_NAME}" \
  -p "127.0.0.1:${STAGING_PORT}:4873" \
  -v "${STAGING_CONF}:/verdaccio/conf/config.yaml:ro" \
  -v "${STAGING_DIR}:/verdaccio/storage" \
  "${VERDACCIO_IMAGE}" >/dev/null

echo "==> Waiting for staging Verdaccio to become ready..."
for i in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${STAGING_PORT}/-/ping" >/dev/null 2>&1; then
    break
  fi
  if [[ "$i" -eq 30 ]]; then
    echo "ERROR: staging Verdaccio failed to start" >&2
    docker logs "${CONTAINER_NAME}" >&2 || true
    exit 1
  fi
  sleep 1
done

echo "==> Harvesting packages via staging Verdaccio:"
printf '    - %s\n' "${PKGS[@]}"

INSTALL_DIR="${TMP_WORK}/harvest"
mkdir -p "${INSTALL_DIR}"
cat > "${INSTALL_DIR}/package.json" <<'EOF'
{
  "name": "airgap-offline-harvest",
  "private": true,
  "version": "0.0.0"
}
EOF

# Use an isolated npm cache so every dependency tarball & metadata is guaranteed
# to be fetched through staging Verdaccio (not served from host ~/.npm cache).
npm install \
  --prefix "${INSTALL_DIR}" \
  --registry "http://127.0.0.1:${STAGING_PORT}" \
  --cache "${TMP_WORK}/npm-cache" \
  --no-audit \
  --no-fund \
  --ignore-scripts \
  "${PKGS[@]}"

docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true

TIMESTAMP="$(date -u +"%Y%m%d-%H%M%S")"
if [[ -z "${OUTPUT_PATH}" ]]; then
  if [[ "${FULL_MODE}" == "true" ]]; then
    OUTPUT_PATH="${ROOT_DIR}/dist/verdaccio-storage-full-${TIMESTAMP}.tar.gz"
  else
    OUTPUT_PATH="${ROOT_DIR}/dist/verdaccio-storage-delta-${TIMESTAMP}.tar.gz"
  fi
fi

mkdir -p "$(dirname "${OUTPUT_PATH}")"

if [[ "${FULL_MODE}" == "true" || "${PREV_MARKER_EXISTS}" == "false" ]]; then
  echo "==> Exporting FULL Verdaccio storage to ${OUTPUT_PATH}..."
  tar -czf "${OUTPUT_PATH}" -C "${STAGING_DIR}" .
else
  echo "==> Computing changed package directories since last sync..."
  # For every file newer than MARKER_FILE, identify its package directory
  # (either "<pkg>" or "@scope/<pkg>") and export the ENTIRE package directory
  # so package.json metadata + all tarballs stay consistent on import.
  CHANGED_DIRS_FILE="${TMP_WORK}/changed-dirs.txt"
  (
    cd "${STAGING_DIR}"
    find . -mindepth 2 -type f -newer "${MARKER_FILE}" | while IFS= read -r rel; do
      rel="${rel#./}"
      first="${rel%%/*}"
      if [[ "${first}" == @* ]]; then
        rest="${rel#*/}"
        second="${rest%%/*}"
        echo "${first}/${second}"
      else
        echo "${first}"
      fi
    done | sort -u > "${CHANGED_DIRS_FILE}"
  )

  if [[ ! -s "${CHANGED_DIRS_FILE}" ]]; then
    echo "No new or updated packages detected since last sync."
    exit 0
  fi

  COUNT="$(wc -l < "${CHANGED_DIRS_FILE}" | xargs)"
  echo "==> Exporting DELTA archive (${COUNT} package directories) to ${OUTPUT_PATH}..."
  tar -czf "${OUTPUT_PATH}" -C "${STAGING_DIR}" -T "${CHANGED_DIRS_FILE}"
fi

# Advance marker to the end of this run
touch "${MARKER_FILE}"

echo ""
echo "DONE! Exported archive:"
ls -lh "${OUTPUT_PATH}"
