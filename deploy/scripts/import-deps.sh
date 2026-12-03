#!/usr/bin/env bash
set -euo pipefail

# Unified ONE-COMMAND intranet dependency importer.
# Automatically detects and imports:
#   - A unified bundle from online/sync-deps.{ps1,sh} (deps-*.tar.gz)
#   - A standalone Verdaccio archive (verdaccio-storage-*.tar.gz)
#   - A standalone PyPI archive (pypi-packages-*.tar.gz)
#
# Usage:
#   ./deploy/scripts/import-deps.sh /path/to/deps-delta-YYYYMMDD-HHMMSS.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS_DIR="${ROOT_DIR}/deploy/scripts"
ARCHIVE="${1:-}"

if [[ -z "${ARCHIVE}" || ! -f "${ARCHIVE}" ]]; then
  echo "Usage: $0 <path-to-deps-or-mirror-tar.gz>" >&2
  exit 1
fi

if [[ -f "${ARCHIVE}.sha256" ]] && command -v sha256sum >/dev/null 2>&1; then
  echo "==> Verifying SHA256 checksum..."
  (cd "$(dirname "${ARCHIVE}")" && sha256sum -c "$(basename "${ARCHIVE}").sha256")
fi

# Inspect top-level entries to determine archive kind
LISTING="$(tar -tzf "${ARCHIVE}" | head -n 50)"

if echo "${LISTING}" | grep -qE '(^|\./)DEPS-MANIFEST\.txt$'; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  tar -xzf "${ARCHIVE}" -C "${TMP_DIR}"
  echo "==> Detected unified dependency bundle:"
  cat "${TMP_DIR}/DEPS-MANIFEST.txt"
  if [[ -f "${TMP_DIR}/verdaccio-delta.tar.gz" ]]; then
    "${SCRIPTS_DIR}/import-npm-delta.sh" "${TMP_DIR}/verdaccio-delta.tar.gz"
  fi
  if [[ -f "${TMP_DIR}/pypi-delta.tar.gz" ]]; then
    "${SCRIPTS_DIR}/import-pypi-delta.sh" "${TMP_DIR}/pypi-delta.tar.gz"
  fi
elif echo "${LISTING}" | grep -qE '\.whl$'; then
  "${SCRIPTS_DIR}/import-pypi-delta.sh" "${ARCHIVE}"
else
  "${SCRIPTS_DIR}/import-npm-delta.sh" "${ARCHIVE}"
fi

echo ""
echo "ALL DEPENDENCIES IMPORTED SUCCESSFULLY!"
