# Intranet Coding Agent Deployment Runbook

> **Audience**: An AI Coding Agent executing on an **air-gapped Ubuntu server** (no public internet) with a human operator present to supply environment values and complete browser actions.
> **Scope**: First-time full deployment (Branch A), periodic batch delta import of Skills + Suites + dependencies (Branch B, recommended for ongoing updates), standalone npm/PyPI dependency sync (Branch C), and standalone Skill Suite Bundle import (Branch D).

## Operating Contract

1. **Air-gap execution**: Run exclusively against local archives, loaded Docker images, and intranet endpoints. Never attempt to reach public internet hosts (`github.com`, `ghcr.io`, `npmjs.org`, `pypi.org`).
2. **Single intake gate**: Discover everything observable on the host first (Step 0). Then ask the operator for all missing values in **one** numbered message and wait for confirmation before writing secrets or starting containers.
3. **Strict step gates**: Every step ends with a **Completion Criterion**. Verify it before advancing. If any criterion fails, stop and consult [`docs/agent-deploy-troubleshooting.md`](./agent-deploy-troubleshooting.md) before retrying.
4. **Secret hygiene**: Write passwords, API keys, and OIDC secrets only to `deploy/.env` and `deploy/oidc.env` (both gitignored). Print masked values (`***`) in all chat replies and logs.
5. **Single source of truth**: Execute the repo's scripts in `deploy/scripts/` and configs in `deploy/` directly rather than hand-rewriting equivalent commands.

---

## Step 0 — Host Preflight & Single Intake Gate

### 0.1 Read-only host discovery (run immediately without asking)

Run one shell check to gather host facts:

```bash
uname -a
cat /etc/os-release | grep -E '^(NAME|VERSION)='
docker --version
docker compose version
python3 --version
df -h / /opt /var/lib/docker 2>/dev/null || df -h /
ss -tlnp 2>/dev/null | grep -E ':(80|443|14873|15432|16379|18080|18081|18088)\b' || true
```

Also check whether `/opt/airgap-skill-marketplace` already exists and whether the operator mentioned a bundle directory path.
*(Default host ports use a dedicated `1xxxx` block—`18088` Web, `18080` API, `14873` Verdaccio, `18081` pypiserver, `15432` Postgres, `16379` Redis—to avoid clashes with common `8080/8081/5432/6379` services. If any `1xxxx` port is occupied, pick a free alternative and set it in `deploy/.env`.)*

### 0.2 Ask the operator ONCE for missing inputs

Present a 3-line summary of the preflight check (OS, Docker Compose v2 status, free disk, any port conflicts), then ask ONLY the unresolved items below in a single block:

1. **Task branch**:
   - **Branch A**: First-time full intranet deployment
   - **Branch B (Recommended ongoing sync)**: Periodic batch delta import (`skillhub-batch-delta-*.tar.gz` — Skills + Suites + npm/PyPI deps in one shot)
   - **Branch C**: Standalone incremental dependency import (`deps-delta-*.tar.gz` / `verdaccio-*` / `pypi-*`)
   - **Branch D**: Standalone Skill Suite Bundle import (`*-suite-bundle-*.zip`)
2. **Transfer file paths** on this Ubuntu host:
   - Offline bundle directory (`skillhub-offline-bundle-v0.2.29/`), batch delta archive (`skillhub-batch-delta-*.tar.gz`), or standalone dependency/suite archive path
3. *(Branch A only)* **Deployment parameters**:
   - Install directory (default: `/opt/airgap-skill-marketplace`)
   - Public SkillHub URL (e.g., `https://skillhub.internal.example.com`, or `http://<host-ip>:18088` for initial HTTP smoke test) + whether behind an HTTPS reverse proxy (`yes`/`no`)
   - Internal OpenAI-compatible LLM for `skill-scanner`: `BASE_URL` (ending with `/v1`), `API_KEY`, `MODEL` — or `skip for now`
   - Authentik OIDC: `CLIENT_ID`, `CLIENT_SECRET`, `ISSUER_URI` (must end with `/`, e.g. `https://<authentik>/application/o/skillhub/`) — or `configure later`
   - Intranet private CA root certificate path (`.crt`/`.pem`) — or `none`
   - Should this host configure Nginx reverse proxy from `deploy/nginx/skillhub-proxy.conf.example`? (`yes` with TLS cert/key paths, or `no` if using an external reverse proxy / HTTP test)

**Completion Criterion (Step 0)**:
- Docker Engine + Docker Compose v2 are present, target disk has `>= 10 GB` free (Branch A), no blocking port conflicts exist on required ports, and the operator has confirmed the branch and all required inputs.

---

## Branch A — First-Time Full Intranet Deployment

Execute Steps A1 through A7 strictly in order.

### Step A1 — Unpack Repo & Import Offline Bundle

```bash
INSTALL_DIR="/opt/airgap-skill-marketplace"   # use operator's confirmed path
BUNDLE_DIR="<confirmed-bundle-dir>"

sudo mkdir -p "${INSTALL_DIR}"
sudo chown "$(id -u):$(id -g)" "${INSTALL_DIR}"
tar -xzf "${BUNDLE_DIR}/skill-marketplace-files.tar.gz" -C "${INSTALL_DIR}"
cd "${INSTALL_DIR}"

./deploy/scripts/import-bundle.sh "${BUNDLE_DIR}"
```

Verify loaded images and mirror directories:

```bash
docker images --format '{{.Repository}}:{{.Tag}}' | grep -E 'skillhub|postgres|redis|verdaccio|pypiserver' | sort
ls -la deploy/verdaccio/storage deploy/pypi/packages | head -n 30
```

**Completion Criterion (Step A1)**:
- `import-bundle.sh` exited `0` with SHA256 verification passing.
- All 7 images are loaded (`skillhub-server`, `skillhub-web`, `skillhub-scanner`, `postgres:16-alpine`, `redis:7-alpine`, `verdaccio/verdaccio:6`, `pypiserver/pypiserver:v2.3.2`).
- `deploy/.env` exists and `SKILLHUB_DOWNLOAD_ANON_COOKIE_SECRET` no longer contains `replace-with-`.

---

### Step A2 — Configure `deploy/.env` & Optional `deploy/oidc.env`

1. Update `deploy/.env` with confirmed values:
   - `SKILLHUB_PUBLIC_BASE_URL=<confirmed-url-without-trailing-slash>`
   - `POSTGRES_PASSWORD=<operator-value OR generated via openssl rand -hex 16>`
   - `BOOTSTRAP_ADMIN_PASSWORD=<operator-value OR generated strong password — record privately for operator>`
   - Behind HTTPS reverse proxy: set `SKILLHUB_TRUST_FORWARDED_PROTO=true` and `SESSION_COOKIE_SECURE=true`.
   - Direct HTTP smoke test: set `SKILLHUB_TRUST_FORWARDED_PROTO=false` and `SESSION_COOKIE_SECURE=false`.
   - Internal LLM provided: set `SKILL_SCANNER_LLM_BASE_URL`, `SKILL_SCANNER_LLM_API_KEY`, `SKILL_SCANNER_LLM_MODEL`. If skipped, leave all three empty (`skill-scanner` still runs static YARA rules).
2. If Authentik OIDC parameters were provided:
   - Copy `deploy/oidc.env.example` to `deploy/oidc.env`.
   - Fill `SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_AUTHENTIK_CLIENT_ID`, `..._CLIENT_SECRET`, and `..._ISSUER_URI` (ensure trailing `/`).
   - Confirm in Authentik Admin that the Provider Redirect URI is set to `<SKILLHUB_PUBLIC_BASE_URL>/login/oauth2/code/authentik`.
3. Validate rendered Compose configuration:

```bash
cd "${INSTALL_DIR}"
docker compose --env-file deploy/.env -f deploy/docker-compose.yml config -q
```

**Completion Criterion (Step A2)**:
- `docker compose ... config -q` exits `0`.
- `grep -E 'replace-with-' deploy/.env deploy/oidc.env 2>/dev/null` returns zero matches on active (uncommented) keys (except intentionally blank LLM keys if LLM was skipped).

---

### Step A3 — Private CA Trust Injection *(Skip if operator answered `none`)*

```bash
cd "${INSTALL_DIR}"
cp "<confirmed-ca-cert-path>" deploy/certs/internal-ca.crt
./deploy/scripts/build-truststore.sh
```

Uncomment both lines in `deploy/.env`:
- `SKILLHUB_JAVA_TOOL_OPTIONS=-Djavax.net.ssl.trustStore=/etc/skillhub/certs/cacerts -Djavax.net.ssl.trustStorePassword=changeit`
- `SCANNER_SSL_CERT_FILE=/etc/skillhub/certs/ca-bundle.pem`

**Completion Criterion (Step A3)**:
- Both `deploy/certs/cacerts` and `deploy/certs/ca-bundle.pem` exist and are non-empty (`test -s`).

---

### Step A4 — Start Full Stack & Verify Core Health

```bash
cd "${INSTALL_DIR}"
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --wait
docker compose -f deploy/docker-compose.yml --env-file deploy/.env ps
```

Run local endpoint checks (reading configured ports from `deploy/.env`):

```bash
set -a && source deploy/.env && set +a
curl -fsS "http://127.0.0.1:${WEB_PORT:-18088}/nginx-health"
curl -fsS "http://127.0.0.1:${API_PORT:-18080}/actuator/health"
curl -fsS "http://127.0.0.1:${VERDACCIO_PORT:-14873}/-/ping"
curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/health"
curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/simple/" | head -n 20
```

**Completion Criterion (Step A4)**:
- All 7 long-running services (`postgres`, `redis`, `skill-scanner`, `server`, `web`, `verdaccio`, `pypiserver`) show `healthy`, and `storage-permissions` shows `Exited (0)`.
- All 5 `curl` checks return HTTP 200; `/actuator/health` reports `"UP"`; Verdaccio `/-/ping` returns `{}`; `pypiserver` `/simple/` lists packages.

---

### Step A5 — HTTPS Reverse Proxy *(Skip if using external proxy or HTTP smoke test)*

1. Copy `deploy/nginx/skillhub-proxy.conf.example` to `/etc/nginx/sites-available/skillhub.conf`, substitute the confirmed domain names and TLS cert/key paths, symlink into `/etc/nginx/sites-enabled/`.
2. Test and reload:

```bash
sudo nginx -t && sudo systemctl reload nginx
curl -fsS ${CA_FLAG:-} "<SKILLHUB_PUBLIC_BASE_URL>/nginx-health"
```

*(Where `CA_FLAG` is `--cacert deploy/certs/internal-ca.crt` if using a private CA.)*

**Completion Criterion (Step A5)**:
- `nginx -t` exits `0` and the HTTPS `/nginx-health` request returns HTTP 200.

---

### Step A6 — Import Skill Suite Bundles *(Skip if no ZIP paths supplied)*

For each confirmed Suite Bundle ZIP, run the idempotent importer against the local API port (`http://127.0.0.1:${API_PORT:-18080}`):

```bash
cd "${INSTALL_DIR}"
set -a && source deploy/.env && set +a
./deploy/scripts/import-suite-bundle.sh \
  --url "http://127.0.0.1:${API_PORT:-18080}" \
  --bundle "<path-to-suite-bundle.zip>" \
  --username admin \
  --password "<BOOTSTRAP_ADMIN_PASSWORD>"
```

**Completion Criterion (Step A6)**:
- Each `import-suite-bundle.sh` invocation exits `0` with `SUITE_DRAFT_CREATED` (or `WAITING_FOR_MEMBERS`).
- Record the Web review URL printed by the script (`<SKILLHUB_PUBLIC_BASE_URL>/dashboard/suites`) so the operator can click **Submit → Approve** to publish each Suite.

---

### Step A7 — Final Verification & Operational Handoff

1. Verify offline mirrors serve real packages:
   ```bash
   set -a && source deploy/.env && set +a
   curl -fsS "http://127.0.0.1:${VERDACCIO_PORT:-14873}/@astron-team%2fskillhub" | head -c 200 && echo ""
   curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/simple/python-docx/" | grep -i '\.whl' | head -n 5
   ```
2. Ask the operator to verify in their browser:
   - Open `<SKILLHUB_PUBLIC_BASE_URL>` (confirm fast load with zero hung external CDN requests).
   - Sign in via **Authentik SSO** (if configured) and publish any imported Suite drafts under `/dashboard/suites`.
   - *(Optional PoC Security Scan test)* Publish `skills/poc-test/poc-benign-hello` (should pass) and `skills/poc-test/poc-malicious-canary` (should be flagged/blocked; delete afterward).
3. Offer to schedule a daily automated backup via `crontab` (add `--include-mirrors` if you also want offline Verdaccio/PyPI directories snapshotted alongside PostgreSQL & `skillhub_storage`):
   ```bash
   # Daily 02:30 UTC backup with 14-day retention (append --include-mirrors to include npm/PyPI mirrors)
   30 2 * * * /opt/airgap-skill-marketplace/deploy/scripts/backup.sh >> /var/log/skillhub-backup.log 2>&1
   ```
4. Print a clean handoff summary containing:
   - Intranet URLs (SkillHub Web, Verdaccio npm mirror, pypiserver PyPI mirror)
   - Copy-pasteable client onboarding commands for **Windows 10** (`client/setup-client.ps1`) and **Ubuntu** (`client/setup-client.sh`) from `docs/developer-quickstart.md`
   - Reminder to disable `BOOTSTRAP_ADMIN_ENABLED=false` once Authentik admin access is verified

**Completion Criterion (Step A7)**:
- Mirror package checks pass, operator confirms Web UI loads cleanly, and handoff summary is delivered.

---

## Branch B — Periodic Batch Delta Import (Skills + Suites + Dependencies, Recommended)

Use this branch whenever the operator transfers a unified `skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz` produced by `online/sync-batch-delta.ps1`.

Follow [`docs/agent-import-batch-delta.md`](./agent-import-batch-delta.md) (or run directly):

```bash
cd "${INSTALL_DIR}"
./deploy/scripts/import-batch-delta.sh "<path-to-skillhub-batch-delta-*.tar.gz>"
```

*(For OIDC-only servers where local bootstrap admin is disabled, pass `SKILLHUB_TOKEN="<token>"`.)*

**Completion Criterion (Branch B)**:
- `import-batch-delta.sh` exits `0` and prints `BATCH DELTA IMPORT COMPLETED SUCCESSFULLY!`.
- Report any newly created Suite draft review URLs (`<SKILLHUB_PUBLIC_BASE_URL>/dashboard/suites`) to the operator.

---

## Branch C — Standalone Incremental Dependency Import (`npm` + `PyPI`)

Use this branch when the operator transfers a standalone `deps-delta-*.tar.gz` (from `online/sync-deps.{ps1,sh}`), `verdaccio-storage-*.tar.gz`, or `pypi-packages-*.tar.gz`.

```bash
cd "${INSTALL_DIR}"
./deploy/scripts/import-deps.sh "<path-to-delta-archive.tar.gz>"
```

Verify mirrors are healthy and serving the newly added package(s):

```bash
set -a && source deploy/.env && set +a
curl -fsS "http://127.0.0.1:${VERDACCIO_PORT:-14873}/-/ping"
curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/health"
# Replace <pkg> with a newly imported npm or Python package name:
# curl -fsS "http://127.0.0.1:${VERDACCIO_PORT:-14873}/<npm-pkg>" | head -c 200
# curl -fsS "http://127.0.0.1:${PYPI_PORT:-18081}/simple/<pypi-pkg>/" | grep -i '\.whl' | head -n 5
```

**Completion Criterion (Branch C)**:
- `import-deps.sh` exits `0`, both mirrors respond HTTP 200, and the newly imported package metadata/wheels appear in the index.

---

## Branch D — Standalone Skill Suite Bundle Import

Use this branch when the operator transfers a standalone `*-suite-bundle-*.zip` (from `client/pack-suite-bundle.{ps1,sh}` or `online/sync-github-skills.ps1`).

1. Prefer API Token (`--token`) if Authentik SSO is active, or `--username`/`--password` if local bootstrap admin is enabled:
   ```bash
   cd "${INSTALL_DIR}"
   set -a && source deploy/.env && set +a
   ./deploy/scripts/import-suite-bundle.sh \
     --url "http://127.0.0.1:${API_PORT:-18080}" \
     --bundle "<path-to-suite-bundle.zip>" \
     --token "<SKILLHUB_API_TOKEN>"
   ```
   *(If targeting HTTPS with a private CA, pass `--ca-cert deploy/certs/internal-ca.crt`.)*
2. Report the Suite draft review URL (`<SKILLHUB_PUBLIC_BASE_URL>/dashboard/suites`) to the operator so they can approve & publish the new version.

**Completion Criterion (Branch D)**:
- `import-suite-bundle.sh` exits `0` with `SUITE_DRAFT_CREATED` or `WAITING_FOR_MEMBERS`, and the operator receives the exact Web URL to publish it.

---

## Troubleshooting Reference (On Demand Only)

If **any** completion criterion above fails, read [`docs/agent-deploy-troubleshooting.md`](./agent-deploy-troubleshooting.md) and match the exact failure symptom before taking corrective action.
