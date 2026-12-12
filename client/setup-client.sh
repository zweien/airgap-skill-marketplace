#!/usr/bin/env bash
set -euo pipefail

# Intranet developer workstation bootstrap script (macOS / Linux)
#   1. Verifies Node.js & npm
#   2. Optionally configures intranet private CA trust (npm cafile + NODE_EXTRA_CA_CERTS)
#   3. Sets the user's default npm registry and @astron-team registry to Verdaccio
#   4. Installs @astron-team/skillhub globally from Verdaccio
#   5. Persists the intranet SkillHub registry URL in ~/.skillhub/config.json
#   6. Ensures the universal ~/.agents/skills directory exists
#
# Usage:
#   ./client/setup-client.sh \
#     --skillhub-url https://skillhub.internal.example.com \
#     --npm-registry http://192.0.2.10:14873 \
#     [--pypi-index-url http://192.0.2.10:18081/simple/] \
#     [--ca-cert /path/to/internal-ca.crt] \
#     [--cli-version latest]

SKILLHUB_URL="${SKILLHUB_REGISTRY:-}"
NPM_REGISTRY="${AIRGAP_NPM_REGISTRY:-}"
PYPI_INDEX_URL="${AIRGAP_PYPI_INDEX_URL:-}"
CA_CERT="${NODE_EXTRA_CA_CERTS:-}"
CLI_VERSION="latest"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skillhub-url)
      SKILLHUB_URL="$2"
      shift 2
      ;;
    --npm-registry)
      NPM_REGISTRY="$2"
      shift 2
      ;;
    --pypi-index-url)
      PYPI_INDEX_URL="$2"
      shift 2
      ;;
    --ca-cert)
      CA_CERT="$2"
      shift 2
      ;;
    --cli-version)
      CLI_VERSION="$2"
      shift 2
      ;;
    --set-global-npm)
      # Compatibility with existing setup commands. Verdaccio is now the default.
      shift
      ;;
    -h|--help)
      sed -n '3,19p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${SKILLHUB_URL}" || -z "${NPM_REGISTRY}" ]]; then
  echo "ERROR: both --skillhub-url and --npm-registry are required." >&2
  echo "Example: $0 --skillhub-url https://skillhub.internal.example.com --npm-registry http://192.0.2.10:14873" >&2
  exit 1
fi

SKILLHUB_URL="${SKILLHUB_URL%/}"
NPM_REGISTRY="${NPM_REGISTRY%/}"

for cmd in node npm; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: '$cmd' not found. Please install Node.js (v18+) first." >&2
    exit 1
  fi
done

if [[ -n "${CA_CERT}" ]]; then
  if [[ ! -f "${CA_CERT}" ]]; then
    echo "ERROR: CA cert file not found: ${CA_CERT}" >&2
    exit 1
  fi
  CA_CERT="$(cd "$(dirname "${CA_CERT}")" && pwd)/$(basename "${CA_CERT}")"
  echo "==> Configuring private CA trust (${CA_CERT})..."
  export NODE_EXTRA_CA_CERTS="${CA_CERT}"
  npm config set cafile "${CA_CERT}"
  echo "    NOTE: Add this line to your ~/.bashrc or ~/.zshrc for future shells:"
  echo "      export NODE_EXTRA_CA_CERTS=\"${CA_CERT}\""
fi

echo "==> Setting the current user's npm registries to ${NPM_REGISTRY}..."
npm config set --location=user "registry=${NPM_REGISTRY}" "@astron-team:registry=${NPM_REGISTRY}"

EFFECTIVE_REGISTRIES="$(npm config get registry @astron-team:registry)"
if ! grep -Fxq "registry=${NPM_REGISTRY}" <<< "${EFFECTIVE_REGISTRIES}" ||
   ! grep -Fxq "@astron-team:registry=${NPM_REGISTRY}" <<< "${EFFECTIVE_REGISTRIES}"; then
  echo "WARNING: A project or environment override is taking precedence over the user's npm registries. Check the project's .npmrc and npm environment variables." >&2
fi

echo "==> Installing @astron-team/skillhub@${CLI_VERSION} from ${NPM_REGISTRY}..."
npm install -g "@astron-team/skillhub@${CLI_VERSION}" \
  --registry "${NPM_REGISTRY}" \
  --no-audit \
  --no-fund

# Raise hardcoded 500-file ZIP extraction limit in @astron-team/skillhub CLI so icon-rich skills (e.g. ppt-master) install cleanly
CLI_ENTRY_JS="$(npm root -g)/@astron-team/skillhub/dist/index.js"
if [[ -f "${CLI_ENTRY_JS}" ]]; then
  node -e '
    const fs = require("fs");
    const p = process.argv[1];
    const src = fs.readFileSync(p, "utf8");
    const m = src.match(/var MAX_ZIP_ENTRIES = (\d+);/);
    if (m && Number(m[1]) < 20000) {
      fs.writeFileSync(p, src.replace(/var MAX_ZIP_ENTRIES = \d+;/, "var MAX_ZIP_ENTRIES = 20000;"), "utf8");
      console.log(`==> Raised @astron-team/skillhub CLI MAX_ZIP_ENTRIES from ${m[1]} to 20000.`);
    }
  ' "${CLI_ENTRY_JS}" || echo "WARNING: could not patch CLI MAX_ZIP_ENTRIES in ${CLI_ENTRY_JS}" >&2
fi

echo "==> Ensuring universal skills directory ~/.agents/skills exists..."
mkdir -p "${HOME}/.agents/skills" "${HOME}/.skillhub"

echo "==> Writing registry URL into ~/.skillhub/config.json (preserving existing keys)..."
node -e '
  const fs = require("fs");
  const path = require("path");
  const cfgPath = path.join(process.env.HOME, ".skillhub", "config.json");
  let data = {};
  if (fs.existsSync(cfgPath)) {
    try { data = JSON.parse(fs.readFileSync(cfgPath, "utf8").replace(/^\uFEFF/, "")); } catch {}
  }
  data.registry = process.argv[1];
  fs.writeFileSync(cfgPath, JSON.stringify(data, null, 2) + "\n", "utf8");
' "${SKILLHUB_URL}"

if [[ -n "${PYPI_INDEX_URL}" ]]; then
  PYPI_URL="${PYPI_INDEX_URL%/}"
  [[ "${PYPI_URL}" != */simple ]] && PYPI_URL="${PYPI_URL}/simple/" || PYPI_URL="${PYPI_URL}/"
  PYPI_HOST="$(printf '%s' "${PYPI_URL}" | sed -E 's|^https?://([^/:]+).*|\1|')"
  PIP_CONF_DIR="${HOME}/.config/pip"
  PIP_CONF="${PIP_CONF_DIR}/pip.conf"
  mkdir -p "${PIP_CONF_DIR}"
  {
    echo "[global]"
    echo "index-url = ${PYPI_URL}"
    if [[ "${PYPI_URL}" == http://* ]]; then
      echo "trusted-host = ${PYPI_HOST}"
    fi
    if [[ -n "${CA_CERT}" ]]; then
      echo "cert = ${CA_CERT}"
    fi
  } > "${PIP_CONF}"
  echo "==> Configured pip offline index in ${PIP_CONF} -> ${PYPI_URL}"
fi

echo ""
echo "=================================================================="
echo "Setup complete! Verified CLI version:"
skillhub --version || true
echo ""
echo "Quick start (default universal directory: ~/.agents/skills):"
echo "  1. Sign in via Authentik SSO (Device Flow):"
echo "       skillhub login"
echo "  2. Search skills:"
echo "       skillhub search \"\""
echo "  3. Install a skill globally (~/.agents/skills):"
echo "       skillhub install <namespace>/<slug> --dir ~/.agents/skills"
echo "  4. Install a skill into the current repo only (./.agents/skills):"
echo "       skillhub install <namespace>/<slug> --dir ./.agents/skills"
echo "  5. Check and apply updates:"
echo "       skillhub outdated --dir ~/.agents/skills"
echo "       skillhub upgrade <namespace>/<slug> --dir ~/.agents/skills"
echo "=================================================================="
