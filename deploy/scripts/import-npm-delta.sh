#!/usr/bin/env bash
set -euo pipefail

# Merge a full or incremental Verdaccio storage archive produced by
# online/sync-npm-delta.sh (or .ps1) into the intranet Verdaccio storage volume
# and restart the Verdaccio container cleanly if running.
#
# Usage:
#   ./deploy/scripts/import-npm-delta.sh /path/to/verdaccio-storage-delta-YYYYMMDD.tar.gz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
STORAGE_DIR="${DEPLOY_DIR}/verdaccio/storage"
ARCHIVE="${1:-}"

if [[ -z "${ARCHIVE}" || ! -f "${ARCHIVE}" ]]; then
  echo "Usage: $0 <path-to-verdaccio-storage-tar.gz>" >&2
  exit 1
fi

mkdir -p "${STORAGE_DIR}"

# Check whether verdaccio container is currently running under this compose project
VERDACCIO_RUNNING=false
if command -v docker >/dev/null 2>&1 && [[ -f "${DEPLOY_DIR}/.env" ]]; then
  if docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" ps --status running --services 2>/dev/null | grep -qx "verdaccio"; then
    VERDACCIO_RUNNING=true
  fi
fi

if [[ "${VERDACCIO_RUNNING}" == "true" ]]; then
  echo "==> Stopping intranet Verdaccio briefly for atomic storage merge..."
  docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" stop verdaccio
fi

echo "==> Extracting ${ARCHIVE} into ${STORAGE_DIR}..."
# Never overwrite intranet htpasswd or local Verdaccio DB secret if present in the archive.
tar -xzf "${ARCHIVE}" -C "${STORAGE_DIR}" \
  --exclude='./htpasswd' --exclude='htpasswd' \
  --exclude='./.verdaccio-db.json' --exclude='.verdaccio-db.json'

# Rebuild .verdaccio-db.json package list so upstream-cached tarballs also appear in Verdaccio Web UI.
if command -v python3 >/dev/null 2>&1; then
  python3 - "${STORAGE_DIR}" <<'PY'
import json, pathlib, sys
s = pathlib.Path(sys.argv[1])
pkgs = sorted(
    p.relative_to(s).parent.as_posix()
    for p in s.rglob("package.json")
    if p.relative_to(s).parent.as_posix()
    and not p.relative_to(s).parent.as_posix().startswith(".")
    and any(p.parent.glob("*.tgz"))
)
db_path = s / ".verdaccio-db.json"
db = {"list": []}
if db_path.is_file():
    try:
        loaded = json.loads(db_path.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            db = loaded
    except Exception:
        pass
if not db.get("secret"):
    db.pop("secret", None)
db["list"] = pkgs
db_path.write_text(json.dumps(db) + "\n", encoding="utf-8")
print(f"==> Indexed {len(pkgs)} npm package(s) in .verdaccio-db.json for Verdaccio Web UI.")
PY
fi

# Verdaccio container runs as uid 10001:65533; ensure readability/writability.
if chown -R 10001:65533 "${STORAGE_DIR}" 2>/dev/null; then
  chmod -R u+rwX,go+rX "${STORAGE_DIR}" 2>/dev/null || true
else
  # Non-root execution cannot chown to 10001; grant group/other write so uid 10001 can write .verdaccio-db.json.
  chmod -R a+rwX "${STORAGE_DIR}" 2>/dev/null || true
fi

if [[ "${VERDACCIO_RUNNING}" == "true" ]]; then
  echo "==> Restarting intranet Verdaccio..."
  docker compose -f "${DEPLOY_DIR}/docker-compose.yml" --env-file "${DEPLOY_DIR}/.env" start verdaccio
fi

echo "DONE! Intranet Verdaccio storage updated at ${STORAGE_DIR}."
