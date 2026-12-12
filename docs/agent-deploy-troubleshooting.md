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
  - **Web UI homepage shows empty list while `npm view`/`npm install` works**: Verdaccio 6 Web UI only lists packages recorded in `deploy/verdaccio/storage/.verdaccio-db.json` (`"list"`), whereas upstream-cached packages aren't added automatically. Re-run `./deploy/scripts/import-npm-delta.sh` (which rebuilds `.verdaccio-db.json` for all directories containing `package.json` + `*.tgz`) and restart `verdaccio`.
  - If a specific npm package is missing, harvest it online with `online/sync-deps.{ps1,sh}` and import via `./deploy/scripts/import-deps.sh`.

---

## 6. `pypiserver` missing wheel or stale `/simple/` index after delta import

- **Symptom**: `ERROR: Could not find a version that satisfies the requirement ...` on developer workstation even though the `.whl` file exists in `deploy/pypi/packages/`.
- **Diagnostic**:
  Check the developer's Python version & OS (`python3 --version` and `uname -m`), verify the wheel exists on disk, and check what `pypiserver` actually serves:
  ```bash
  ls deploy/pypi/packages | grep -i "<package-name>"
  curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/simple/<package-name>/"
  ```
- **Fix**:
  - **Stale cache**: Ensure `deploy/docker-compose.yml` launches `pypiserver` with `--backend simple-dir` (not the default `cached-dir` auto backend) and run `docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d pypiserver` (or `restart pypiserver`).
  - For a missing Python version or platform, check the harvest matrix. By default it covers Python 3.12 and 3.13 on Windows x64 and Linux x64 with glibc 2.28 or later. Re-run `online/sync-deps.{ps1,sh}` and import the resulting archive with `./deploy/scripts/import-deps.sh`.

---

## 7. Large Skill / Suite / Batch import errors (`Too many files`, HTTP 429, `max rounds`)

- **Diagnostic**: Inspect the script's last JSON error output and server logs:
  ```bash
  docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 60 server | grep -iE 'bundle|suite|publish|429|error'
  ```
- **Common causes & fixes**:
  - **`Package validation failed: Too many files: more than 100`**: Set `SKILLHUB_PUBLISH_MAX_FILE_COUNT=20000` in `deploy/docker-compose.yml` / `deploy/.env` and recreate `server`.
  - **`skill-scanner` logs an HTTP 400 ZIP entry limit for a package with at most 20,000 entries**. Sync `deploy/docker-compose.yml` and `deploy/scanner/marketplace_scanner_app.py`, then recreate the scanner with `docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --no-deps --force-recreate skill-scanner`. The packaged scanner entry point accepts up to 20,000 ZIP entries.
  - **HTTP `429 Too Many Requests` during batch or large Suite imports**: Set `SKILLHUB_RATELIMIT_CATEGORIES_PUBLISH_AUTHENTICATED=120` in `deploy/docker-compose.yml` / `deploy/.env` and recreate `server`. Latest `import-batch-delta.sh` and `import-suite-bundle.sh` also back off 10s and retry automatically.
  - **`Suite Bundle confirmation is disabled`**: Confirm `SKILLHUB_SUITE_BUNDLE_CONFIRMATION_ENABLED=true` and `SKILLHUB_SUITE_REVIEW_WRITES_ENABLED=true` in `deploy/.env`, then recreate `server`.
  - **`Target Suite coordinate already exists`**: Use `./deploy/scripts/import-batch-delta.sh` (which auto-adapts `SUITE.yaml` from `CREATE` to `UPDATE` with the live `baseVersion`), or repackage with `-Mode UPDATE -BaseVersion <prev>`.
  - **`REPREVIEW_REQUIRED` exceeded default 25 rounds**: Re-run `./deploy/scripts/import-suite-bundle.sh` with `--max-rounds 40` (idempotent; reuses already-published members).
  - **Nginx `413 Request Entity Too Large`**: Target local API `http://127.0.0.1:${API_PORT:-18080}` directly when running on the Ubuntu host, or increase `client_max_body_size 120m` in Nginx.

---

## 8. Client `skillhub` CLI returns `Error: unexpected failure`

- **On `login` / `list` / `whoami` (Windows 10)**: PowerShell 5.1 `Set-Content -Encoding UTF8` writes a UTF-8 BOM (`0xEF 0xBB 0xBF`) into `%USERPROFILE%\.skillhub\config.json`, crashing the Node JSON parser. Re-run the latest `client/setup-client.ps1` (which writes BOM-free UTF-8 and strips existing BOMs).
- **On `skillhub install` of large (>500-file) Skills (e.g. `ppt-master`)**: Upstream `@astron-team/skillhub` CLI hardcodes `var MAX_ZIP_ENTRIES = 500;` in `dist/index.js` and masks the thrown error as `Error: unexpected failure`. Re-run the latest `client/setup-client.ps1` / `setup-client.sh`, which automatically raises `MAX_ZIP_ENTRIES` to `20000` (matching the server limit).

---

## 9. Rollback / Recovery

If an upgrade or migration fails and a backup exists under `backups/skillhub-backup-*`:

```bash
cd "${INSTALL_DIR}"
./deploy/scripts/restore.sh /path/to/skillhub-backup-YYYYMMDD-HHMMSS --yes
```

Verify all services return `healthy` with `docker compose -f deploy/docker-compose.yml --env-file deploy/.env ps`.
