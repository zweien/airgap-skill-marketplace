#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Intranet ONE-COMMAND Periodic Batch Delta Importer
# Imports a unified archive created by online/sync-batch-delta.ps1:
#   dist/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz
#
# Automatically & idempotently executes in order:
#   1. SHA256 verification (archive + inner artifacts)
#   2. Offline npm (Verdaccio) & PyPI (pypiserver) delta import
#   3. Batch single-Skill publishing (skips already-published versions)
#   4. Batch Skill Suite Bundle import (via import-suite-bundle.sh)
#   5. Offline Python dependency dry-run verification (Linux + Windows)
#
# Usage:
#   ./deploy/scripts/import-batch-delta.sh /tmp/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz
#
# Optional flags:
#   --url <base-url>        SkillHub API URL (default: http://127.0.0.1:<API_PORT from deploy/.env>)
#   --token <api-token>     SkillHub API token (recommended for OIDC-only instances; or set SKILLHUB_TOKEN)
#   --username <user>       Override local admin username (default: from deploy/.env)
#   --password <pass>       Override local admin password (default: from deploy/.env)
#   --ca-cert <path>        Custom CA PEM for HTTPS endpoints
#   --skip-deps             Skip importing npm/PyPI deps even if present
#   --skip-verify           Skip post-import offline pip --dry-run check
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
SCRIPTS_DIR="${DEPLOY_DIR}/scripts"
ENV_FILE="${DEPLOY_DIR}/.env"

ARCHIVE=""
BASE_URL=""
PYPI_URL=""
API_TOKEN="${SKILLHUB_TOKEN:-}"
USERNAME=""
PASSWORD=""
CA_CERT=""
SKIP_DEPS=0
SKIP_VERIFY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) BASE_URL="$2"; shift 2 ;;
    --pypi-url) PYPI_URL="$2"; shift 2 ;;
    --token) API_TOKEN="$2"; shift 2 ;;
    --username) USERNAME="$2"; shift 2 ;;
    --password) PASSWORD="$2"; shift 2 ;;
    --ca-cert) CA_CERT="$2"; shift 2 ;;
    --skip-deps) SKIP_DEPS=1; shift ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    -h|--help) sed -n '4,26p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *)
      if [[ -z "${ARCHIVE}" ]]; then
        ARCHIVE="$1"
      else
        echo "Unexpected positional argument: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "${ARCHIVE}" || ! -f "${ARCHIVE}" ]]; then
  echo "Usage: $0 <path-to-skillhub-batch-delta-*.tar.gz> [options]" >&2
  exit 1
fi

for cmd in tar curl python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: required command '${cmd}' not found in PATH" >&2
    exit 1
  fi
done

read_env_val() {
  local key="$1"
  local fallback="${2:-}"
  if [[ -f "${ENV_FILE}" ]]; then
    local val
    val="$(tr -d '\r' < "${ENV_FILE}" | grep -E "^${key}=" | tail -n1 | cut -d= -f2- | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//" || true)"
    if [[ -n "${val}" ]]; then
      printf '%s' "${val}"
      return 0
    fi
  fi
  printf '%s' "${fallback}"
}

API_PORT="$(read_env_val API_PORT 18080)"
PYPI_PORT="$(read_env_val PYPI_PORT 18081)"
if [[ -z "${BASE_URL}" ]]; then
  BASE_URL="http://127.0.0.1:${API_PORT}"
fi
BASE_URL="${BASE_URL%/}"
if [[ -z "${PYPI_URL}" ]]; then
  PYPI_URL="http://127.0.0.1:${PYPI_PORT}/simple/"
fi
PYPI_HOST="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.urlparse(sys.argv[1]).hostname or "127.0.0.1")' "${PYPI_URL}")"

if [[ -f "${ARCHIVE}.sha256" ]] && command -v sha256sum >/dev/null 2>&1; then
  echo "==> [0/4] Verifying batch archive SHA256 checksum..."
  (cd "$(dirname "${ARCHIVE}")" && sha256sum -c "$(basename "${ARCHIVE}").sha256")
fi

WORK_DIR="$(mktemp -d /tmp/skillhub-batch-import.XXXXXX)"
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "==> Extracting batch archive into temporary workspace..."
tar -xzf "${ARCHIVE}" -C "${WORK_DIR}"

MANIFEST="${WORK_DIR}/BATCH-MANIFEST.json"
if [[ ! -f "${MANIFEST}" ]]; then
  echo "ERROR: BATCH-MANIFEST.json not found in ${ARCHIVE}. Is this a batch delta archive?" >&2
  exit 1
fi

read -r SKILL_COUNT SUITE_COUNT DEPS_REL DEPS_SHA VERIFY_REQ_REL < <(
  python3 - "${MANIFEST}" <<'PY'
import json, sys
m = json.loads(open(sys.argv[1], encoding="utf-8").read())
skills = m.get("skills") or []
suites = m.get("suites") or []
print(
    len(skills),
    len(suites),
    m.get("depsArchive") or "-",
    m.get("depsSha256") or "-",
    m.get("verifyRequirements") or "-",
)
PY
)

echo "==> Batch contents: ${SKILL_COUNT} single skill(s), ${SUITE_COUNT} suite bundle(s), deps=${DEPS_REL}"

# --- Step 1: Import offline npm / PyPI dependency delta -----------------------
if [[ "${SKIP_DEPS}" -eq 0 && "${DEPS_REL}" != "-" ]]; then
  DEPS_PATH="${WORK_DIR}/${DEPS_REL}"
  if [[ ! -f "${DEPS_PATH}" ]]; then
    echo "ERROR: declared deps archive missing: ${DEPS_REL}" >&2
    exit 1
  fi
  if [[ "${DEPS_SHA}" != "-" ]] && command -v sha256sum >/dev/null 2>&1; then
    echo "${DEPS_SHA}  ${DEPS_PATH}" | sha256sum -c - >/dev/null
  fi
  echo ""
  echo "==> [1/4] Importing offline npm / PyPI dependencies..."
  "${SCRIPTS_DIR}/import-deps.sh" "${DEPS_PATH}"
else
  echo ""
  echo "==> [1/4] No dependency delta to import (or --skip-deps set)."
fi

# --- Step 2: Publish single Skills idempotently -------------------------------
SKILLS_FAILED=0
if [[ "${SKILL_COUNT}" -gt 0 ]]; then
  echo ""
  echo "==> [2/4] Publishing ${SKILL_COUNT} single Skill(s) to ${BASE_URL}..."
  set +e
  BATCH_ENV_FILE="${ENV_FILE}" \
  BATCH_API_TOKEN="${API_TOKEN}" \
  BATCH_USERNAME="${USERNAME}" \
  BATCH_PASSWORD="${PASSWORD}" \
  BATCH_CA_CERT="${CA_CERT}" \
  python3 - "${MANIFEST}" "${WORK_DIR}" "${BASE_URL}" <<'PY'
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import tempfile

manifest_path = pathlib.Path(sys.argv[1])
work_dir = pathlib.Path(sys.argv[2])
base_url = sys.argv[3].rstrip("/")
env_file = pathlib.Path(os.environ.get("BATCH_ENV_FILE", ""))

env = {}
if env_file.is_file():
    for raw in env_file.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip().strip('"').strip("'")

api_token = os.environ.get("BATCH_API_TOKEN", "").strip()
username = os.environ.get("BATCH_USERNAME", "").strip() or env.get("BOOTSTRAP_ADMIN_USERNAME", "admin")
password = os.environ.get("BATCH_PASSWORD", "").strip() or env.get("BOOTSTRAP_ADMIN_PASSWORD", "")
ca_cert = os.environ.get("BATCH_CA_CERT", "").strip()

curl_tls = ["--cacert", ca_cert] if ca_cert else []
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
skills = manifest.get("skills") or []

def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

published = 0
skipped = 0
failed = 0

with tempfile.TemporaryDirectory() as td:
    cookie_jar = pathlib.Path(td) / "cookies.txt"
    auth_state = {"args": [], "signed_in": False}

    def ensure_auth():
        if auth_state["signed_in"]:
            return
        if api_token:
            auth_state["args"] = ["-H", f"Authorization: Bearer {api_token}"]
            auth_state["signed_in"] = True
            return
        if not password:
            raise RuntimeError(
                "No --token/SKILLHUB_TOKEN provided and BOOTSTRAP_ADMIN_PASSWORD is empty in deploy/.env."
            )
        login_json = pathlib.Path(td) / "login.json"
        login_json.write_text(json.dumps({"username": username, "password": password}), encoding="utf-8")
        subprocess.run(
            ["curl", "-fsS", *curl_tls, "-c", str(cookie_jar), "-b", str(cookie_jar), f"{base_url}/api/v1/auth/providers"],
            check=True,
            stdout=subprocess.DEVNULL,
        )

        def read_xsrf() -> str:
            for line in cookie_jar.read_text(encoding="utf-8").splitlines():
                parts = line.split("\t")
                if len(parts) >= 7 and parts[5] == "XSRF-TOKEN":
                    return parts[6]
            raise RuntimeError("XSRF-TOKEN cookie not found during local login")

        r = subprocess.run(
            [
                "curl", "-fsS", *curl_tls, "-c", str(cookie_jar), "-b", str(cookie_jar),
                "-X", "POST", f"{base_url}/api/v1/auth/local/login",
                "-H", "Content-Type: application/json",
                "-H", f"X-XSRF-TOKEN: {read_xsrf()}",
                "--data-binary", f"@{login_json}",
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        data = json.loads(r.stdout)
        if data.get("code") != 0:
            raise RuntimeError(f"Admin login failed: {data.get('msg')}")
        auth_state["args"] = ["-c", str(cookie_jar), "-b", str(cookie_jar), "-H", f"X-XSRF-TOKEN: {read_xsrf()}"]
        auth_state["signed_in"] = True

    for item in skills:
        ns = item.get("namespace") or "global"
        slug = item["slug"]
        ver = str(item.get("version") or "")
        vis = item.get("visibility") or "PUBLIC"
        zip_path = work_dir / item["file"]
        expected_sha = item.get("sha256") or ""

        if not zip_path.is_file():
            print(f"  [FAIL] {ns}/{slug}@{ver}: missing file {item['file']}", file=sys.stderr)
            failed += 1
            continue
        if expected_sha and sha256_file(zip_path) != expected_sha:
            print(f"  [FAIL] {ns}/{slug}@{ver}: SHA256 mismatch", file=sys.stderr)
            failed += 1
            continue

        # Idempotent check: skip if same version is already PUBLISHED
        check = subprocess.run(
            ["curl", "-sS", *curl_tls, f"{base_url}/api/v1/skills/{ns}/{slug}"],
            capture_output=True,
            text=True,
        )
        if check.returncode == 0 and check.stdout.strip().startswith("{"):
            try:
                info = json.loads(check.stdout)
                pv = (info.get("data") or {}).get("publishedVersion") or {}
                if ver and pv.get("version") == ver and pv.get("status") == "PUBLISHED":
                    print(f"  [SKIP] {ns}/{slug}@{ver} already PUBLISHED")
                    skipped += 1
                    continue
            except Exception:
                pass

        try:
            ensure_auth()
            pub_out = ""
            for attempt in range(4):
                pub = subprocess.run(
                    [
                        "curl", "-sS", "-w", "\n__HTTP_STATUS__:%{http_code}", *curl_tls, *auth_state["args"],
                        "-X", "POST", f"{base_url}/api/v1/skills/{ns}/publish",
                        "-F", f"file=@{zip_path};type=application/zip",
                        "-F", f"visibility={vis}",
                        "-F", "confirmWarnings=true",
                    ],
                    capture_output=True,
                    text=True,
                )
                body, _, status_line = pub.stdout.rpartition("\n__HTTP_STATUS__:")
                if status_line.strip() == "429" and attempt < 3:
                    print(f"  [WAIT] {ns}/{slug}@{ver}: rate-limited (HTTP 429); backing off 10s...")
                    import time
                    time.sleep(10)
                    continue
                pub_out = body if status_line else pub.stdout
                break
            resp = json.loads(pub_out) if pub_out.strip().startswith("{") else {"code": -1, "msg": pub_out or pub.stderr}
            if resp.get("code") == 0:
                d = resp.get("data") or {}
                print(f"  [OK]   {ns}/{slug}@{d.get('version', ver)} -> status={d.get('status')} files={d.get('fileCount')}")
                published += 1
            else:
                msg = str(resp.get("msg") or resp)
                print(f"  [FAIL] {ns}/{slug}@{ver}: {msg}", file=sys.stderr)
                if "Too many files" in msg:
                    print("         Hint: raise SKILLHUB_PUBLISH_MAX_FILE_COUNT=20000 in deploy/docker-compose.yml and recreate server.", file=sys.stderr)
                failed += 1
        except Exception as exc:
            print(f"  [FAIL] {ns}/{slug}@{ver}: {exc}", file=sys.stderr)
            failed += 1

print(f"Single Skills summary: published={published}, skipped={skipped}, failed={failed}")
sys.exit(1 if failed > 0 else 0)
PY
  SKILLS_FAILED=$?
  set -e
else
  echo ""
  echo "==> [2/4] No single Skills in this batch."
fi

# --- Step 3: Import Suite Bundles via import-suite-bundle.sh ------------------
SUITES_FAILED=0
if [[ "${SUITE_COUNT}" -gt 0 ]]; then
  echo ""
  echo "==> [3/4] Importing ${SUITE_COUNT} Suite Bundle(s) to ${BASE_URL}..."
  EFF_USER=""
  EFF_PASS=""
  if [[ -z "${API_TOKEN}" ]]; then
    EFF_USER="${USERNAME:-$(read_env_val BOOTSTRAP_ADMIN_USERNAME admin)}"
    EFF_PASS="${PASSWORD:-$(read_env_val BOOTSTRAP_ADMIN_PASSWORD "")}"
    if [[ -z "${EFF_PASS}" ]]; then
      echo "ERROR: Suite import requires --token/SKILLHUB_TOKEN or BOOTSTRAP_ADMIN_PASSWORD in deploy/.env." >&2
      SUITES_FAILED=1
    fi
  fi
  SUITE_TLS_ARGS=()
  CURL_TLS_ARGS=()
  if [[ -n "${CA_CERT}" ]]; then
    SUITE_TLS_ARGS=(--ca-cert "${CA_CERT}")
    CURL_TLS_ARGS=(--cacert "${CA_CERT}")
  fi

  if [[ "${SUITES_FAILED}" -eq 0 ]]; then
    while IFS=$'\t' read -r s_ns s_slug s_ver s_file s_sha; do
      BUNDLE_PATH="${WORK_DIR}/${s_file}"
      if [[ ! -f "${BUNDLE_PATH}" ]]; then
        echo "  [FAIL] Suite ${s_ns}/${s_slug}@${s_ver}: missing file ${s_file}" >&2
        SUITES_FAILED=$((SUITES_FAILED + 1))
        continue
      fi
      if [[ -n "${s_sha}" ]] && command -v sha256sum >/dev/null 2>&1; then
        echo "${s_sha}  ${BUNDLE_PATH}" | sha256sum -c - >/dev/null
      fi

      # Auto-adapt CREATE -> UPDATE (baseVersion) if this Suite already exists on the intranet server
      SUITE_ACTION="CREATE"
      EXISTING_SUITE_VER=""
      SUITE_CHECK_JSON="$(curl -sS "${CURL_TLS_ARGS[@]}" "${BASE_URL}/api/v1/suites/${s_ns}/${s_slug}" 2>/dev/null || true)"
      read -r SUITE_ACTION EXISTING_SUITE_VER < <(
        python3 - "${SUITE_CHECK_JSON}" "${s_ver}" <<'PY'
import json, sys
raw, target_ver = sys.argv[1].strip(), sys.argv[2].strip()
if raw.startswith("{"):
    try:
        r = json.loads(raw)
        d = r.get("data") or {}
        cur_ver = str(d.get("version") or "").strip()
        cur_status = str(d.get("status") or "").strip()
        if r.get("code") == 0 and cur_ver:
            if cur_ver == target_ver and cur_status == "PUBLISHED":
                print("SKIP", cur_ver)
                sys.exit(0)
            print("UPDATE", cur_ver)
            sys.exit(0)
    except Exception:
        pass
print("CREATE", "-")
PY
      )

      if [[ "${SUITE_ACTION}" == "SKIP" ]]; then
        echo "  [SKIP] Suite ${s_ns}/${s_slug}@${s_ver} already PUBLISHED"
        continue
      fi

      EFFECTIVE_BUNDLE="${BUNDLE_PATH}"
      if [[ "${SUITE_ACTION}" == "UPDATE" && "${EXISTING_SUITE_VER}" != "-" ]]; then
        EFFECTIVE_BUNDLE="${WORK_DIR}/adapted-${s_slug}-${s_ver}.zip"
        echo "  --> Existing Suite ${s_ns}/${s_slug}@${EXISTING_SUITE_VER} detected; auto-adapting SUITE.yaml to UPDATE (baseVersion=${EXISTING_SUITE_VER})..."
        python3 - "${BUNDLE_PATH}" "${EFFECTIVE_BUNDLE}" "${EXISTING_SUITE_VER}" <<'PY'
import re, sys, zipfile
src, dst, base_ver = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(src, "r") as zin, zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.strip("/") == "SUITE.yaml":
            txt = data.decode("utf-8").replace("\r\n", "\n")
            txt = re.sub(r"(?m)^(\s*)mode:\s*CREATE\s*$", rf"\1mode: UPDATE\n\1baseVersion: {base_ver}", txt)
            data = txt.encode("utf-8")
        zout.writestr(info, data)
PY
      fi

      echo "  --> Importing Suite ${s_ns}/${s_slug}@${s_ver} (${s_file})..."
      SUITE_LOG="${WORK_DIR}/suite-${s_slug}.log"
      if SKILLHUB_TOKEN="${API_TOKEN}" \
         SKILLHUB_ADMIN_USERNAME="${EFF_USER}" \
         SKILLHUB_ADMIN_PASSWORD="${EFF_PASS}" \
         "${SCRIPTS_DIR}/import-suite-bundle.sh" --url "${BASE_URL}" --bundle "${EFFECTIVE_BUNDLE}" "${SUITE_TLS_ARGS[@]}" 2>&1 | tee "${SUITE_LOG}"; then
        echo "  [OK]   Suite ${s_ns}/${s_slug}@${s_ver}"
      else
        if grep -q "Target Suite coordinate already exists" "${SUITE_LOG}" 2>/dev/null; then
          echo "  [HINT] An unpublished draft for ${s_ns}/${s_slug} likely exists. Approve/publish or discard it at ${BASE_URL}/dashboard/suites/${s_ns}/${s_slug} and re-run." >&2
        fi
        echo "  [FAIL] Suite ${s_ns}/${s_slug}@${s_ver}" >&2
        SUITES_FAILED=$((SUITES_FAILED + 1))
      fi
    done < <(
      python3 - "${MANIFEST}" <<'PY'
import json, sys
m = json.loads(open(sys.argv[1], encoding="utf-8").read())
for s in m.get("suites") or []:
    print(f"{s.get('namespace','global')}\t{s['slug']}\t{s.get('version','')}\t{s['file']}\t{s.get('sha256','')}")
PY
    )
  fi
else
  echo ""
  echo "==> [3/4] No Suite Bundles in this batch."
fi

# --- Step 4: Offline Python dependency verification ---------------------------
VERIFY_FAILED=0
if [[ "${SKIP_VERIFY}" -eq 0 && "${VERIFY_REQ_REL}" != "-" && -f "${WORK_DIR}/${VERIFY_REQ_REL}" ]]; then
  echo ""
  echo "==> [4/4] Verifying offline PyPI resolution against ${PYPI_URL} ..."
  if python3 -m pip --version >/dev/null 2>&1; then
    if python3 -m pip install --dry-run --no-cache-dir \
      --index-url "${PYPI_URL}" \
      --trusted-host "${PYPI_HOST}" \
      -r "${WORK_DIR}/${VERIFY_REQ_REL}" >/dev/null; then
      echo "  [OK]   Ubuntu Linux ($(python3 -V)) offline pip --dry-run passed"
    else
      echo "  [FAIL] Ubuntu Linux offline pip --dry-run failed" >&2
      VERIFY_FAILED=1
    fi

    if python3 -m pip install --dry-run --no-cache-dir \
      --only-binary=:all: --platform win_amd64 --python-version 3.13 --implementation cp \
      --index-url "${PYPI_URL}" \
      --trusted-host "${PYPI_HOST}" \
      -r "${WORK_DIR}/${VERIFY_REQ_REL}" >/dev/null; then
      echo "  [OK]   Windows 10 (win_amd64 cp313) offline pip --dry-run passed"
    else
      echo "  [FAIL] Windows 10 (win_amd64 cp313) offline pip --dry-run failed" >&2
      VERIFY_FAILED=1
    fi
  else
    echo "  [NOTE] Host python3 has no pip module; verifying pypiserver /health instead..."
    curl -fsS "http://127.0.0.1:${PYPI_PORT}/health" >/dev/null && echo "  [OK]   pypiserver /health OK"
  fi
else
  echo ""
  echo "==> [4/4] No Python requirements to verify in this batch (or --skip-verify set)."
fi

echo ""
echo "========================================================================"
if [[ "${SKILLS_FAILED}" -eq 0 && "${SUITES_FAILED}" -eq 0 && "${VERIFY_FAILED}" -eq 0 ]]; then
  echo "BATCH DELTA IMPORT COMPLETED SUCCESSFULLY!"
  echo "========================================================================"
  exit 0
else
  echo "BATCH DELTA IMPORT FINISHED WITH ERRORS (skills=${SKILLS_FAILED}, suites=${SUITES_FAILED}, verify=${VERIFY_FAILED})." >&2
  echo "========================================================================" >&2
  exit 1
fi
