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
LISTING="$(tar -tzf "${ARCHIVE}" | sed -n '1,50p')"

if echo "${LISTING}" | grep -qE '(^|\./)DEPS-MANIFEST\.txt$'; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  tar -xzf "${ARCHIVE}" -C "${TMP_DIR}"
  echo "==> Detected unified dependency bundle:"
  cat "${TMP_DIR}/DEPS-MANIFEST.txt"
  if [[ -f "${TMP_DIR}/verdaccio-delta.tar.gz" ]]; then
    bash "${SCRIPTS_DIR}/import-npm-delta.sh" "${TMP_DIR}/verdaccio-delta.tar.gz"
  fi
  if [[ -f "${TMP_DIR}/pypi-delta.tar.gz" ]]; then
    bash "${SCRIPTS_DIR}/import-pypi-delta.sh" "${TMP_DIR}/pypi-delta.tar.gz"
  fi
  if [[ -f "${TMP_DIR}/dsh-market.json" ]]; then
    dest="${ROOT_DIR}/deploy/mirror-portal/dsh-market/index.json"
    python3 - "${TMP_DIR}/dsh-market.json" "$dest" <<'PY'
import json, os, pathlib, sys
source, target = map(pathlib.Path, sys.argv[1:])
data = json.loads(source.read_bytes())
if data.get('format') != 1 or not isinstance(data.get('plugins'), list):
    raise SystemExit('Invalid DSH index')
old = json.loads(target.read_bytes()) if target.exists() else {}
history = {p['name']: p['versions'] for p in old.get('plugins', [])}
for plugin in data['plugins']:
    if not plugin.get('name') or not plugin.get('versions'):
        raise SystemExit('Incomplete DSH plugin')
    incoming = {v['version'] for v in plugin['versions']}
    plugin['versions'].extend(v for v in history.get(plugin['name'], []) if v['version'] not in incoming)
target.parent.mkdir(parents=True, exist_ok=True)
tmp = target.with_suffix('.json.new')
tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
tmp.chmod(0o644)
os.replace(tmp, target)
print('Updated DSH plugin index.')
PY
  fi
elif echo "${LISTING}" | grep -qE '\.whl$'; then
  bash "${SCRIPTS_DIR}/import-pypi-delta.sh" "${ARCHIVE}"
else
  bash "${SCRIPTS_DIR}/import-npm-delta.sh" "${ARCHIVE}"
fi

echo ""
echo "ALL DEPENDENCIES IMPORTED SUCCESSFULLY!"
