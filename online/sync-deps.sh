#!/usr/bin/env bash
set -euo pipefail

# Unified ONE-COMMAND dependency harvester for Linux/macOS internet hosts.
# Harvests both npm and PyPI dependencies and packs any updates into a SINGLE
# transfer archive: dist/deps-delta-YYYYMMDD-HHMMSS.tar.gz
#
# Usage:
#   ./online/sync-deps.sh
#   ./online/sync-deps.sh --full
#   ./online/sync-deps.sh --npm-pkg "tsx@latest" --pypi-pkg "requests"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FULL_MODE=false
SKIP_NPM=false
SKIP_PYPI=false
NPM_PKGS=()
PYPI_PKGS=()
OUTPUT_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full) FULL_MODE=true; shift ;;
    --skip-npm) SKIP_NPM=true; shift ;;
    --skip-pypi) SKIP_PYPI=true; shift ;;
    --npm-pkg) NPM_PKGS+=("$2"); shift 2 ;;
    --pypi-pkg) PYPI_PKGS+=("$2"); shift 2 ;;
    --output) OUTPUT_PATH="$2"; shift 2 ;;
    -h|--help) sed -n '3,12p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

TMP_BUNDLE="$(mktemp -d)"
trap 'rm -rf "${TMP_BUNDLE}"' EXIT
PARTS=()

if [[ "${SKIP_NPM}" != "true" ]]; then
  echo "================ [1/2] Harvesting npm dependencies ================"
  NPM_ARGS=(--output "${TMP_BUNDLE}/verdaccio-delta.tar.gz")
  [[ "${FULL_MODE}" == "true" ]] && NPM_ARGS+=(--full)
  for p in "${NPM_PKGS[@]}"; do NPM_ARGS+=(--pkg "${p}"); done
  "${ROOT_DIR}/online/sync-npm-delta.sh" "${NPM_ARGS[@]}"
  if [[ -f "${TMP_BUNDLE}/verdaccio-delta.tar.gz" ]]; then
    PARTS+=("verdaccio-delta.tar.gz")
    cp "${ROOT_DIR}/deploy/mirror-portal/dsh-market/index.json" "${TMP_BUNDLE}/dsh-market.json"
    PARTS+=("dsh-market.json")
  fi
fi

if [[ "${SKIP_PYPI}" != "true" ]]; then
  echo "================ [2/2] Harvesting PyPI dependencies ==============="
  PYPI_ARGS=(--output "${TMP_BUNDLE}/pypi-delta.tar.gz")
  [[ "${FULL_MODE}" == "true" ]] && PYPI_ARGS+=(--full)
  for p in "${PYPI_PKGS[@]}"; do PYPI_ARGS+=(--pkg "${p}"); done
  "${ROOT_DIR}/online/sync-pypi-delta.sh" "${PYPI_ARGS[@]}"
  [[ -f "${TMP_BUNDLE}/pypi-delta.tar.gz" ]] && PARTS+=("pypi-delta.tar.gz")
fi

if [[ ${#PARTS[@]} -eq 0 ]]; then
  echo "No new npm or PyPI dependencies detected since last sync. Nothing to transfer."
  exit 0
fi

TIMESTAMP="$(date -u +"%Y%m%d-%H%M%S")"
KIND="delta"
[[ "${FULL_MODE}" == "true" ]] && KIND="full"
[[ -z "${OUTPUT_PATH}" ]] && OUTPUT_PATH="${ROOT_DIR}/dist/deps-${KIND}-${TIMESTAMP}.tar.gz"
mkdir -p "$(dirname "${OUTPUT_PATH}")"

cat > "${TMP_BUNDLE}/DEPS-MANIFEST.txt" <<EOF
kind=unified-deps-bundle
mode=${KIND}
created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
parts=$(IFS=,; echo "${PARTS[*]}")
EOF

tar -czf "${OUTPUT_PATH}" -C "${TMP_BUNDLE}" .
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$(dirname "${OUTPUT_PATH}")" && sha256sum "$(basename "${OUTPUT_PATH}")" > "$(basename "${OUTPUT_PATH}").sha256")
fi

echo ""
echo "DONE! Transfer this SINGLE file to the intranet and run ./deploy/scripts/import-deps.sh:"
ls -lh "${OUTPUT_PATH}"
