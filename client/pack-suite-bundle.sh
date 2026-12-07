#!/usr/bin/env bash
set -euo pipefail

# Package a directory of Agent Skills (each containing SKILL.md) into a single
# iflytek/skillhub Suite Bundle ZIP (SUITE.yaml + skills/<slug>/...) for Web UI import.
#
# Usage:
#   ./client/pack-suite-bundle.sh \
#     --skills-dir /path/to/my-suite/skills \
#     --slug engineering-skills \
#     [--namespace global] \
#     [--version 1.0.0] \
#     [--entry setup-guide] \
#     [--display-name "Engineering Skills"] \
#     [--summary "Curated engineering workflow skills"] \
#     [--visibility PUBLIC] \
#     [--mode CREATE|UPDATE] \
#     [--base-version 1.0.0] \
#     [--output dist/engineering-skills-suite-bundle-1.0.0.zip]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILLS_DIR=""
SLUG=""
NAMESPACE="global"
VERSION="1.0.0"
ENTRY=""
DISPLAY_NAME=""
SUMMARY=""
OVERVIEW=""
VISIBILITY="PUBLIC"
MODE="CREATE"
BASE_VERSION=""
OUTPUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skills-dir) SKILLS_DIR="$2"; shift 2 ;;
    --slug) SLUG="$2"; shift 2 ;;
    --namespace) NAMESPACE="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --entry) ENTRY="$2"; shift 2 ;;
    --display-name) DISPLAY_NAME="$2"; shift 2 ;;
    --summary) SUMMARY="$2"; shift 2 ;;
    --overview) OVERVIEW="$2"; shift 2 ;;
    --visibility) VISIBILITY="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --base-version) BASE_VERSION="$2"; shift 2 ;;
    --output) OUTPUT="$2"; shift 2 ;;
    -h|--help) sed -n '4,19p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "${SKILLS_DIR}" || -z "${SLUG}" ]]; then
  echo "ERROR: --skills-dir and --slug are required." >&2
  exit 1
fi
case "${VISIBILITY}" in
  PUBLIC|NAMESPACE_ONLY|PRIVATE) ;;
  *) echo "ERROR: --visibility must be PUBLIC, NAMESPACE_ONLY, or PRIVATE (got '${VISIBILITY}')." >&2; exit 1 ;;
esac
case "${MODE}" in
  CREATE) ;;
  UPDATE)
    if [[ -z "${BASE_VERSION}" ]]; then
      echo "ERROR: --base-version is required when --mode is UPDATE." >&2
      exit 1
    fi
    ;;
  *) echo "ERROR: --mode must be CREATE or UPDATE (got '${MODE}')." >&2; exit 1 ;;
esac
if ! command -v zip >/dev/null 2>&1; then
  echo "ERROR: 'zip' command not found in PATH." >&2
  exit 1
fi

SKILLS_DIR="$(cd "${SKILLS_DIR}" && pwd)"
MEMBERS=()
while IFS= read -r d; do
  [[ -f "${d}/SKILL.md" ]] && MEMBERS+=("$(basename "${d}")")
done < <(find "${SKILLS_DIR}" -mindepth 1 -maxdepth 1 -type d | sort)

if [[ ${#MEMBERS[@]} -eq 0 ]]; then
  echo "ERROR: no skill directories containing SKILL.md found under ${SKILLS_DIR}" >&2
  exit 1
fi
if [[ ${#MEMBERS[@]} -gt 100 ]]; then
  echo "ERROR: SkillHub supports at most 100 members per Suite (found ${#MEMBERS[@]})." >&2
  exit 1
fi

if [[ -z "${ENTRY}" ]]; then
  ENTRY="${MEMBERS[0]}"
fi
FOUND_ENTRY=false
for m in "${MEMBERS[@]}"; do
  [[ "${m}" == "${ENTRY}" ]] && FOUND_ENTRY=true
done
if [[ "${FOUND_ENTRY}" != "true" ]]; then
  echo "ERROR: entry skill '${ENTRY}' not found in ${SKILLS_DIR}" >&2
  exit 1
fi

[[ -z "${DISPLAY_NAME}" ]] && DISPLAY_NAME="${SLUG}"
[[ -z "${SUMMARY}" ]] && SUMMARY="Skill Suite containing ${#MEMBERS[@]} skills (entry: ${ENTRY})."
[[ -z "${OVERVIEW}" ]] && OVERVIEW="Start with the entry Skill '${ENTRY}' and follow its guidance to invoke member Skills."
if [[ -z "${OUTPUT}" ]]; then
  mkdir -p "${ROOT_DIR}/dist"
  OUTPUT="${ROOT_DIR}/dist/${SLUG}-suite-bundle-${VERSION}.zip"
else
  mkdir -p "$(dirname "${OUTPUT}")"
fi

TMP_STAGE="$(mktemp -d)"
trap 'rm -rf "${TMP_STAGE}"' EXIT

mkdir -p "${TMP_STAGE}/skills"
for m in "${MEMBERS[@]}"; do
  cp -R "${SKILLS_DIR}/${m}" "${TMP_STAGE}/skills/${m}"
  find "${TMP_STAGE}/skills/${m}" -name '.skillhub' -exec rm -rf {} +
done

yaml_quote() {
  local v="$1"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  v="${v//$'\r'/}"
  v="${v//$'\n'/\\n}"
  printf '"%s"' "${v}"
}

{
  echo "apiVersion: skillhub.iflytek.com/v1alpha1"
  echo "kind: SkillSuiteBundle"
  echo "metadata:"
  echo "  namespace: ${NAMESPACE}"
  echo "  slug: ${SLUG}"
  echo "spec:"
  echo "  mode: ${MODE}"
  if [[ "${MODE}" == "UPDATE" ]]; then
    echo "  baseVersion: ${BASE_VERSION}"
  fi
  echo "  version: ${VERSION}"
  echo "  displayName: $(yaml_quote "${DISPLAY_NAME}")"
  echo "  summary: $(yaml_quote "${SUMMARY}")"
  echo "  overview: $(yaml_quote "${OVERVIEW}")"
  echo "  visibility: ${VISIBILITY}"
  echo "  entry: $(yaml_quote "@${NAMESPACE}/${ENTRY}")"
  echo "  members:"
  for m in "${MEMBERS[@]}"; do
    echo "    - skill: $(yaml_quote "@${NAMESPACE}/${m}")"
    echo "      package:"
    echo "        path: skills/${m}"
    echo "        visibility: ${VISIBILITY}"
  done
} > "${TMP_STAGE}/SUITE.yaml"

rm -f "${OUTPUT}"
ABS_OUT="$(cd "$(dirname "${OUTPUT}")" && pwd)/$(basename "${OUTPUT}")"
(
  cd "${TMP_STAGE}"
  zip -rq "${ABS_OUT}" SUITE.yaml skills -x '*/.DS_Store' '*/Thumbs.db'
)

echo "DONE! Suite Bundle created:"
echo "  Output    : ${ABS_OUT}"
echo "  Coordinate: @${NAMESPACE}/${SLUG}@${VERSION} (entry: @${NAMESPACE}/${ENTRY})"
echo "  Members   : ${#MEMBERS[@]} skills"
ls -lh "${ABS_OUT}"
