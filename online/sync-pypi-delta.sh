#!/usr/bin/env bash
set -euo pipefail

# Harvest Python wheels on an internet-connected machine using Docker (no host
# Python required) across multiple target platforms & Python versions, and
# export a full or incremental delta tar.gz for the intranet pypiserver mirror.
#
# Usage:
#   ./online/sync-pypi-delta.sh
#   ./online/sync-pypi-delta.sh --pkg "requests" --pkg "pyyaml"
#   ./online/sync-pypi-delta.sh --full --output dist/pypi-packages-full.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGING_DIR="${ROOT_DIR}/online/.pypi-staging"
STATE_DIR="${ROOT_DIR}/online/.sync-state"
MARKER_FILE="${STATE_DIR}/last-pypi-sync.marker"
PKG_LIST_FILE="${ROOT_DIR}/online/pypi-packages.txt"
PYTHON_IMAGE="${PYTHON_HARVEST_IMAGE:-python:3.12-slim}"
PIP_INDEX_URL="${PIP_INDEX_URL:-}"
read -r -a PYTHON_VERSIONS <<< "${PYPI_PYTHON_VERSIONS:-3.12 3.13}"
read -r -a PLATFORMS <<< "${PYPI_PLATFORMS:-win_amd64 manylinux_2_28_x86_64}"

FULL_MODE=false
OUTPUT_PATH=""
EXTRA_PKGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full) FULL_MODE=true; shift ;;
    --output) OUTPUT_PATH="$2"; shift 2 ;;
    --pkg) EXTRA_PKGS+=("$2"); shift 2 ;;
    --packages-file) PKG_LIST_FILE="$2"; shift 2 ;;
    -h|--help) sed -n '3,12p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for cmd in docker tar; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH" >&2
    exit 1
  fi
done

mkdir -p "${STAGING_DIR}" "${STATE_DIR}" "${ROOT_DIR}/dist"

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
  echo "ERROR: no Python packages specified (check ${PKG_LIST_FILE} or pass --pkg)" >&2
  exit 1
fi

PREV_MARKER_EXISTS=false
[[ -f "${MARKER_FILE}" ]] && PREV_MARKER_EXISTS=true

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "${TMP_WORK}"' EXIT

printf '%s\n' "${PKGS[@]}" > "${TMP_WORK}/requirements.txt"

INDEX_ARGS=()
[[ -n "${PIP_INDEX_URL}" ]] && INDEX_ARGS=(-i "${PIP_INDEX_URL}")

echo "==> Harvesting Python wheels using ${PYTHON_IMAGE}..."
for plat in "${PLATFORMS[@]}"; do
  PLATFORM_ARGS=(--platform "${plat}")
  if [[ "${plat}" == "manylinux_2_28_x86_64" ]]; then
    for ((minor = 27; minor >= 17; minor--)); do
      PLATFORM_ARGS+=(--platform "manylinux_2_${minor}_x86_64")
    done
    PLATFORM_ARGS+=(--platform manylinux2014_x86_64)
  fi
  for pyver in "${PYTHON_VERSIONS[@]}"; do
    echo "  -> Downloading binary wheels for platform=${plat}, python=${pyver}..."
    docker run --rm \
      -v "${STAGING_DIR}:/out" \
      -v "${TMP_WORK}:/work:ro" \
      "${PYTHON_IMAGE}" \
      pip download \
        --dest /out \
        --only-binary=:all: \
        "${PLATFORM_ARGS[@]}" \
        --python-version "${pyver}" \
        --implementation cp \
        --no-cache-dir \
        "${INDEX_ARGS[@]}" \
        -r /work/requirements.txt
  done
done

TIMESTAMP="$(date -u +"%Y%m%d-%H%M%S")"
if [[ -z "${OUTPUT_PATH}" ]]; then
  if [[ "${FULL_MODE}" == "true" || "${PREV_MARKER_EXISTS}" == "false" ]]; then
    OUTPUT_PATH="${ROOT_DIR}/dist/pypi-packages-full-${TIMESTAMP}.tar.gz"
  else
    OUTPUT_PATH="${ROOT_DIR}/dist/pypi-packages-delta-${TIMESTAMP}.tar.gz"
  fi
fi
mkdir -p "$(dirname "${OUTPUT_PATH}")"

if [[ "${FULL_MODE}" == "true" || "${PREV_MARKER_EXISTS}" == "false" ]]; then
  echo "==> Exporting FULL PyPI archive to ${OUTPUT_PATH}..."
  tar -czf "${OUTPUT_PATH}" -C "${STAGING_DIR}" .
else
  CHANGED_LIST="${TMP_WORK}/changed-wheels.txt"
  (
    cd "${STAGING_DIR}"
    find . -maxdepth 1 -type f -newer "${MARKER_FILE}" | sed 's|^\./||' | sort > "${CHANGED_LIST}"
  )
  if [[ ! -s "${CHANGED_LIST}" ]]; then
    echo "No new Python wheels detected since last sync."
    exit 0
  fi
  COUNT="$(wc -l < "${CHANGED_LIST}" | xargs)"
  echo "==> Exporting DELTA PyPI archive (${COUNT} new wheels) to ${OUTPUT_PATH}..."
  tar -czf "${OUTPUT_PATH}" -C "${STAGING_DIR}" -T "${CHANGED_LIST}"
fi

touch "${MARKER_FILE}"
echo "DONE! Exported PyPI archive:"
ls -lh "${OUTPUT_PATH}"
