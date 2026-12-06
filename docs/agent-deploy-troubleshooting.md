# Intranet Agent Deployment Troubleshooting Reference

Consult this file **only** when a completion criterion in [`docs/agent-deploy-runbook.md`](./agent-deploy-runbook.md) fails. Match the symptom, run the diagnostic command, apply the targeted fix, then re-run that step's completion criterion.

---

## 1. `import-bundle.sh` fails on SHA256 or missing file

- **Symptom**: `sha256sum: ... FAILED` or `docker-images-*.tar.gz not found`.
- **Diagnostic**:
  ```bash
  ls -lh "<BUNDLE_DIR>"
  cat "<BUNDLE_DIR>/SHA256SUMS.txt"
  ```
- **Fix**: Confirm the entire bundle directory was copied completely without truncation (and regenerated with `online/export-bundle.{ps1,sh}` after any repo update). Do not skip checksum failures on corrupted `.tar.gz` archives—re-transfer the mismatched file.

---

## 2. `server` container stays `unhealthy` or exits on startup

- **Diagnostic**:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 120 server
  ```
- **Common causes & fixes**:
  - **`Permission denied` on `/var/lib/skillhub/storage`**: Verify `storage-permissions` exited `0` (`docker compose ps -a`). Re-run `docker compose ... up -d storage-permissions && docker compose ... up -d --force-recreate server`.
  - **Empty OIDC issuer URI / Spring Boot OAuth2 binding error**: An active `deploy/oidc.env` contains empty or invalid `SPRING_SECURITY_OAUTH2_CLIENT_*` values. Either fill valid Authentik OIDC values (with trailing `/` on `ISSUER_URI`) or rename `deploy/oidc.env` to `deploy/oidc.env.disabled` until Authentik is ready, then recreate `server`.
  - **`SKILLHUB_DOWNLOAD_ANON_COOKIE_SECRET` missing**: Confirm `deploy/.env` sets a 32+ byte random string.

---

## 3. Authentik OIDC login fails (`PKIX path building failed` or `redirect_uri_mismatch`)

- **Diagnostic**:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 80 server | grep -iE 'oauth|oidc|pkix|ssl|redirect'
  ```
- **Fix A — `PKIX path building failed` (private CA)**:
  1. Ensure `deploy/certs/internal-ca.crt` contains the full PEM root (+ intermediate if any) CA chain.
  2. Re-run `./deploy/scripts/build-truststore.sh`.
  3. Confirm `SKILLHUB_JAVA_TOOL_OPTIONS` is uncommented in `deploy/.env` and recreate `server`:
     ```bash
     docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --force-recreate server
     ```
- **Fix B — `redirect_uri_mismatch`**:
  1. Verify Authentik OAuth2 Provider Redirect URI exactly equals `<SKILLHUB_PUBLIC_BASE_URL>/login/oauth2/code/authentik` (case-sensitive, exact scheme `https://`).
  2. Verify reverse proxy forwards `X-Forwarded-Proto: https` and `Host`, and `deploy/.env` sets `SKILLHUB_TRUST_FORWARDED_PROTO=true` and `SESSION_COOKIE_SECURE=true` with no trailing slash on `SKILLHUB_PUBLIC_BASE_URL`.

---

## 4. `skill-scanner` errors or hangs during Security Scan

- **Diagnostic**:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 100 skill-scanner
  ```
- **Common causes & fixes**:
  - **Private CA / SSL error calling internal LLM**: Confirm `deploy/certs/ca-bundle.pem` exists (built via `build-truststore.sh`) and `SCANNER_SSL_CERT_FILE=/etc/skillhub/certs/ca-bundle.pem` is uncommented in `deploy/.env`, then recreate `skill-scanner`.
  - **404 / invalid model / auth error**: Verify `SKILL_SCANNER_LLM_BASE_URL` ends with `/v1` (OpenAI-compatible) and test connectivity from inside the container:
    ```bash
    docker compose -f deploy/docker-compose.yml --env-file deploy/.env exec -T skill-scanner \
      python -c "import os, urllib.request; print(urllib.request.urlopen(os.environ['SKILL_SCANNER_LLM_BASE_URL'].rstrip('/') + '/models', timeout=5).status)"
    ```
  - **Temporary fallback**: If the internal LLM endpoint is unavailable during initial smoke testing, leave `SKILL_SCANNER_LLM_*` empty and recreate `skill-scanner` so static YARA scanning continues working.

---

## 5. Verdaccio returns 404 or permission errors (`EACCES`)

- **Diagnostic**:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 60 verdaccio
  ls -la deploy/verdaccio/storage
  ```
- **Fix**:
  - Fix ownership for Verdaccio container UID/GID (`10001:65533`) and restart:
    ```bash
    sudo chown -R 10001:65533 deploy/verdaccio/storage
    docker compose -f deploy/docker-compose.yml --env-file deploy/.env restart verdaccio
    ```
  - Confirm `deploy/verdaccio/config.yaml` has **no** `uplinks:` section and sets `allow_offline: true`.
  - If a specific npm package is missing, harvest it online with `online/sync-deps.{ps1,sh}` and import via `./deploy/scripts/import-deps.sh`.

---

## 6. `pypiserver` missing wheel on Ubuntu 22.04 or Windows 10

- **Symptom**: `ERROR: Could not find a version that satisfies the requirement ...` on developer workstation.
- **Diagnostic**:
  Check the developer's Python version & OS (`python3 --version` and `uname -m`), then check what wheels exist in `deploy/pypi/packages/`:
  ```bash
  ls deploy/pypi/packages | grep -i "<package-name>"
  ```
- **Fix**:
  - Ensure the online harvest included the matching Python minor version (Ubuntu 22.04 = `3.10`, Ubuntu 24.04 = `3.12`) and platform (`manylinux2014_x86_64` or `win_amd64`).
  - Re-run `online/sync-deps.{ps1,sh}` on the online machine and import the delta with `./deploy/scripts/import-deps.sh`.

---

## 7. `import-suite-bundle.sh` fails or hits `max rounds`

- **Diagnostic**: Inspect the script's last JSON error output and server logs:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 60 server | grep -iE 'bundle|suite|error'
  ```
- **Common causes & fixes**:
  - **`Suite Bundle confirmation is disabled`**: Confirm `SKILLHUB_SUITE_BUNDLE_CONFIRMATION_ENABLED=true` and `SKILLHUB_SUITE_REVIEW_WRITES_ENABLED=true` in `deploy/.env`, then recreate `server`.
  - **`Target Suite coordinate already exists`**: The Suite was already created with `mode: CREATE`. Either delete the existing draft in Web UI (`/dashboard/suites`) or repackage with `-Mode UPDATE -BaseVersion <prev>`.
  - **`REPREVIEW_REQUIRED` exceeded default 10 rounds**: Re-run `./deploy/scripts/import-suite-bundle.sh` with `--max-rounds 20` (the script is idempotent and reuses already-published members).
  - **Nginx `413 Request Entity Too Large`**: Target local API `http://127.0.0.1:${API_PORT:-18080}` directly when running on the Ubuntu host, or increase `client_max_body_size 120m` in Nginx.

---

## 8. Rollback / Recovery

If an upgrade or migration fails and a backup exists under `backups/skillhub-backup-*`:

```bash
cd "${INSTALL_DIR}"
./deploy/scripts/restore.sh /path/to/skillhub-backup-YYYYMMDD-HHMMSS --yes
```

Verify all services return `healthy` with `docker compose -f deploy/docker-compose.yml --env-file deploy/.env ps`.
