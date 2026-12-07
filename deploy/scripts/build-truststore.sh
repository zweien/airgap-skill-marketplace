#!/usr/bin/env bash
set -euo pipefail

# Build derived JVM truststore (cacerts) and Python CA bundle (ca-bundle.pem)
# from deploy/certs/internal-ca.crt using the already-loaded local Docker images
# (zero internet required).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/deploy"
CERTS_DIR="${DEPLOY_DIR}/certs"
CA_FILE="${CERTS_DIR}/internal-ca.crt"

if [[ -f "${DEPLOY_DIR}/.env" ]]; then
  # shellcheck disable=SC1090
  set -a && source <(tr -d '\r' < "${DEPLOY_DIR}/.env") && set +a
fi

SKILLHUB_VERSION="${SKILLHUB_VERSION:-v0.2.29}"
SERVER_IMAGE="${SKILLHUB_SERVER_IMAGE:-ghcr.io/iflytek/skillhub-server}:${SKILLHUB_VERSION}"
SCANNER_IMAGE="${SKILLHUB_SCANNER_IMAGE:-ghcr.io/iflytek/skillhub-scanner}:${SKILLHUB_VERSION}"

if [[ ! -f "${CA_FILE}" ]]; then
  echo "ERROR: ${CA_FILE} not found. Place your PEM-encoded intranet root CA there first." >&2
  exit 1
fi

echo "==> [1/2] Building JVM cacerts using ${SERVER_IMAGE}..."
rm -f "${CERTS_DIR}/cacerts"
docker run --rm --user 0:0 \
  -v "${CERTS_DIR}:/certs" \
  --entrypoint sh \
  "${SERVER_IMAGE}" -c '
    set -eu
    BASE_CACERTS="${JAVA_HOME}/lib/security/cacerts"
    if [ ! -f "${BASE_CACERTS}" ]; then
      BASE_CACERTS="/etc/ssl/certs/java/cacerts"
    fi
    cp "${BASE_CACERTS}" /certs/cacerts
    chmod 644 /certs/cacerts
    keytool -importcert -noprompt \
      -alias internal-root-ca \
      -keystore /certs/cacerts \
      -storepass changeit \
      -file /certs/internal-ca.crt
  '

echo "==> [2/2] Building Python ca-bundle.pem using ${SCANNER_IMAGE}..."
rm -f "${CERTS_DIR}/ca-bundle.pem"
docker run --rm --user 0:0 \
  -v "${CERTS_DIR}:/certs" \
  --entrypoint sh \
  "${SCANNER_IMAGE}" -c '
    set -eu
    BASE_BUNDLE="$(python -c "import certifi; print(certifi.where())" 2>/dev/null || echo /etc/ssl/certs/ca-certificates.crt)"
    cat "${BASE_BUNDLE}" > /certs/ca-bundle.pem
    printf "\n" >> /certs/ca-bundle.pem
    cat /certs/internal-ca.crt >> /certs/ca-bundle.pem
    chmod 644 /certs/ca-bundle.pem
  '

echo ""
echo "DONE! Generated:"
ls -lh "${CERTS_DIR}/cacerts" "${CERTS_DIR}/ca-bundle.pem"
echo ""
echo "Next: uncomment SKILLHUB_JAVA_TOOL_OPTIONS and SCANNER_SSL_CERT_FILE in deploy/.env,"
echo "then run: docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --force-recreate server skill-scanner"
