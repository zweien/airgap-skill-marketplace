#!/usr/bin/env bash
set -euo pipefail

# Idempotent SkillHub Suite Bundle importer (Ubuntu / Linux / macOS).
# Automatically handles preview -> confirm -> poll -> retry on REPREVIEW_REQUIRED
# until SUITE_DRAFT_CREATED (or WAITING_FOR_MEMBERS).
#
# Auth modes:
#   1. API Token (recommended for Authentik OIDC instances): --token <sk_...>
#   2. Local admin login (bootstrap/PoC): --username admin --password <pw>
#
# Usage:
#   ./deploy/scripts/import-suite-bundle.sh \
#     --url https://skillhub.internal.example.com \
#     --bundle /path/to/suite-bundle.zip \
#     --token "$SKILLHUB_TOKEN"
#
#   ./deploy/scripts/import-suite-bundle.sh \
#     --url http://127.0.0.1:18080 \
#     --bundle ./dist/matt-pocock-skills-suite-bundle-1.0.0.zip \
#     --username admin --password 'ChangeMe!2026'

BASE_URL="${SKILLHUB_REGISTRY:-http://127.0.0.1:18080}"
BUNDLE_ZIP=""
API_TOKEN="${SKILLHUB_TOKEN:-}"
USERNAME="${SKILLHUB_ADMIN_USERNAME:-}"
PASSWORD="${SKILLHUB_ADMIN_PASSWORD:-}"
CA_CERT=""
MAX_ROUNDS=25
POLL_SECONDS=2

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) BASE_URL="$2"; shift 2 ;;
    --bundle) BUNDLE_ZIP="$2"; shift 2 ;;
    --token) API_TOKEN="$2"; shift 2 ;;
    --username) USERNAME="$2"; shift 2 ;;
    --password) PASSWORD="$2"; shift 2 ;;
    --ca-cert) CA_CERT="$2"; shift 2 ;;
    --max-rounds) MAX_ROUNDS="$2"; shift 2 ;;
    --poll-seconds) POLL_SECONDS="$2"; shift 2 ;;
    -h|--help) sed -n '3,22p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "${BUNDLE_ZIP}" || ! -f "${BUNDLE_ZIP}" ]]; then
  echo "ERROR: --bundle <path-to-suite-bundle.zip> is required and must exist." >&2
  exit 1
fi
if [[ -z "${API_TOKEN}" && ( -z "${USERNAME}" || -z "${PASSWORD}" ) ]]; then
  echo "ERROR: provide either --token <token> OR both --username and --password." >&2
  exit 1
fi

for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH" >&2
    exit 1
  fi
done

BASE_URL="${BASE_URL%/}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT
COOKIE_JAR="${TMP_DIR}/cookies.txt"

CURL_TLS=()
[[ -n "${CA_CERT}" ]] && CURL_TLS=(--cacert "${CA_CERT}")

AUTH_HEADERS=()
if [[ -n "${API_TOKEN}" ]]; then
  AUTH_HEADERS=(-H "Authorization: Bearer ${API_TOKEN}")
else
  echo "==> Signing in to ${BASE_URL} as ${USERNAME}..."
  curl -fsS "${CURL_TLS[@]}" -c "${COOKIE_JAR}" -b "${COOKIE_JAR}" "${BASE_URL}/api/v1/auth/providers" >/dev/null 2>&1 \
    || curl -fsS "${CURL_TLS[@]}" -c "${COOKIE_JAR}" -b "${COOKIE_JAR}" "${BASE_URL}/api/v1/auth/methods" >/dev/null
  XSRF="$(awk '$6 == "XSRF-TOKEN" { val=$7 } END { print val }' "${COOKIE_JAR}")"
  LOGIN_FILE="${TMP_DIR}/login.json"
  python3 -c 'import json,os,pathlib,sys; pathlib.Path(sys.argv[1]).write_text(json.dumps({"username":sys.argv[2],"password":os.environ[" _SH_PW".strip()]}), encoding="utf-8")' "${LOGIN_FILE}" "${USERNAME}" 2>/dev/null \
    || _SH_PW="${PASSWORD}" python3 -c 'import json,os,pathlib,sys; pathlib.Path(sys.argv[1]).write_text(json.dumps({"username":sys.argv[2],"password":os.environ["_SH_PW"]}), encoding="utf-8")' "${LOGIN_FILE}" "${USERNAME}"
  LOGIN_RESP="$(curl -fsS "${CURL_TLS[@]}" -c "${COOKIE_JAR}" -b "${COOKIE_JAR}" \
    -X POST "${BASE_URL}/api/v1/auth/local/login" \
    -H "Content-Type: application/json" \
    -H "X-XSRF-TOKEN: ${XSRF}" \
    --data-binary "@${LOGIN_FILE}")"
  rm -f "${LOGIN_FILE}"
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d.get("code")==0, d' "${LOGIN_RESP}"
  XSRF="$(awk '$6 == "XSRF-TOKEN" { val=$7 } END { print val }' "${COOKIE_JAR}")"
  AUTH_HEADERS=(-c "${COOKIE_JAR}" -b "${COOKIE_JAR}" -H "X-XSRF-TOKEN: ${XSRF}")
fi

for round in $(seq 1 "${MAX_ROUNDS}"); do
  echo "==> [Round ${round}/${MAX_ROUNDS}] Previewing ${BUNDLE_ZIP}..."
  PREVIEW_HTTP=""
  PREVIEW_BODY_FILE="${TMP_DIR}/preview.json"
  for _try in 1 2 3 4; do
    PREVIEW_HTTP="$(curl -sS -o "${PREVIEW_BODY_FILE}" -w '%{http_code}' "${CURL_TLS[@]}" "${AUTH_HEADERS[@]}" \
      -X POST "${BASE_URL}/api/v1/suite-bundles/preview" \
      -F "file=@${BUNDLE_ZIP};type=application/zip")"
    if [[ "${PREVIEW_HTTP}" == "429" ]]; then
      echo "    Rate-limited (HTTP 429) during preview; backing off 10s..."
      sleep 10
      continue
    fi
    break
  done
  if [[ "${PREVIEW_HTTP}" != "200" ]]; then
    echo "ERROR: preview returned HTTP ${PREVIEW_HTTP}:" >&2
    cat "${PREVIEW_BODY_FILE}" >&2
    exit 1
  fi
  PREVIEW_RESP="$(cat "${PREVIEW_BODY_FILE}")"

  IFS=$'\t' read -r PREVIEW_TOKEN WARNING_DIGEST REUSE_CNT CREATE_CNT SUITE_NS SUITE_SLUG < <(
    python3 -c '
import json, sys
r = json.loads(sys.argv[1])
if r.get("code") != 0 or not (r.get("data") or {}).get("previewToken"):
    sys.stderr.write("Preview failed:\n" + json.dumps(r, ensure_ascii=False, indent=2) + "\n")
    sys.exit(1)
d = r["data"]
members = d.get("members") or []
reuse = sum(1 for m in members if m.get("publishAction") in ("REUSE_VERSION", "REFERENCE"))
create = sum(1 for m in members if m.get("publishAction") not in ("REUSE_VERSION", "REFERENCE"))
ns = (d.get("target") or {}).get("namespace") or d.get("namespace") or "global"
slug = (d.get("target") or {}).get("slug") or d.get("slug") or "-"
wd = d.get("warningDigest") or "-"
print(f"{d[\"previewToken\"]}\t{wd}\t{reuse}\t{create}\t{ns}\t{slug}")
' "${PREVIEW_RESP}"
  )
  [[ "${WARNING_DIGEST}" == "-" ]] && WARNING_DIGEST=""
  [[ "${SUITE_SLUG}" == "-" ]] && SUITE_SLUG=""

  echo "    Preview OK: reuse/ref=${REUSE_CNT}, create/update=${CREATE_CNT}"

  IDEM_KEY="$(python3 -c 'import uuid; print(uuid.uuid4())')"
  CONFIRM_BODY="$(python3 -c 'import json,sys; print(json.dumps({"warningDigest":sys.argv[1]}))' "${WARNING_DIGEST}")"
  CONFIRM_BODY_FILE="${TMP_DIR}/confirm.json"
  CONFIRM_HTTP=""
  for _try in 1 2 3 4; do
    CONFIRM_HTTP="$(curl -sS -o "${CONFIRM_BODY_FILE}" -w '%{http_code}' "${CURL_TLS[@]}" "${AUTH_HEADERS[@]}" \
      -X POST "${BASE_URL}/api/v1/suite-bundles/previews/${PREVIEW_TOKEN}/confirm" \
      -H "Content-Type: application/json" \
      -H "Idempotency-Key: ${IDEM_KEY}" \
      -d "${CONFIRM_BODY}")"
    if [[ "${CONFIRM_HTTP}" == "429" ]]; then
      echo "    Rate-limited (HTTP 429) during confirm; backing off 10s..."
      sleep 10
      continue
    fi
    break
  done
  if [[ "${CONFIRM_HTTP}" != "200" ]]; then
    echo "ERROR: confirm returned HTTP ${CONFIRM_HTTP}:" >&2
    cat "${CONFIRM_BODY_FILE}" >&2
    exit 1
  fi
  CONFIRM_RESP="$(cat "${CONFIRM_BODY_FILE}")"

  OP_ID="$(python3 -c '
import json, sys
r = json.loads(sys.argv[1])
if r.get("code") != 0:
    sys.stderr.write("Confirm failed:\n" + json.dumps(r, ensure_ascii=False, indent=2) + "\n")
    sys.exit(1)
print(r["data"]["operationId"])
' "${CONFIRM_RESP}")"

  STATUS="RUNNING"
  for _ in $(seq 1 60); do
    sleep "${POLL_SECONDS}"
    OP_RESP="$(curl -fsS "${CURL_TLS[@]}" "${AUTH_HEADERS[@]}" "${BASE_URL}/api/v1/suite-bundles/operations/${OP_ID}")"
    STATUS="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["data"]["status"])' "${OP_RESP}")"
    [[ "${STATUS}" != "RUNNING" ]] && break
  done

  echo "    Operation ${OP_ID} -> status=${STATUS}"

  if [[ "${STATUS}" == "SUITE_DRAFT_CREATED" ]]; then
    echo ""
    echo "DONE! Suite draft created cleanly."
    [[ -n "${SUITE_SLUG}" ]] && echo "Review & publish in Web UI: ${BASE_URL}/dashboard/suites/${SUITE_NS}/${SUITE_SLUG}"
    exit 0
  elif [[ "${STATUS}" == "WAITING_FOR_MEMBERS" ]]; then
    echo ""
    echo "Submitted! Some member Skills are pending security scan or manual review."
    echo "Track operation in Web UI: ${BASE_URL}/dashboard/suites/publishing/${OP_ID}"
    exit 0
  elif [[ "${STATUS}" == "REPREVIEW_REQUIRED" ]]; then
    echo "    Member state shifted mid-batch; pausing 6s before idempotent re-preview..."
    sleep 6
    continue
  else
    echo "ERROR: unexpected operation status: ${STATUS}" >&2
    echo "${OP_RESP}" >&2
    exit 1
  fi
done

echo "ERROR: reached max rounds (${MAX_ROUNDS}) without completing Suite draft." >&2
exit 1
