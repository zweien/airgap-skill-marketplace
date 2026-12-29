<div align="center">

# Air-Gap Skill Marketplace

The IDRL portal on port `18089` searches local npm packages, Python packages, public Skills, Suites and DSH plugins. The read-only catalog reuses the pypiserver image and refreshes after imports. See the [offline portal update guide](./docs/mirror-portal-update.md) for in-place upgrades and rollback.

**Turnkey offline deployment, air-gapped dependency sync, and developer tooling for a private Agent Skill Marketplace.**

[![CI](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml/badge.svg)](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zweien/airgap-skill-marketplace?display_name=tag&color=blue)](https://github.com/zweien/airgap-skill-marketplace/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](./LICENSE)
[![SkillHub](https://img.shields.io/badge/iflytek%2Fskillhub-v0.2.29-2ea44f.svg)](https://github.com/iflytek/skillhub)
[![Verdaccio](https://img.shields.io/badge/npm_Mirror-Verdaccio_6-4b5e40.svg)](https://verdaccio.org/)
[![pypiserver](https://img.shields.io/badge/PyPI_Mirror-pypiserver_2.3.2-3776ab.svg)](https://github.com/pypiserver/pypiserver)
[![Agent Skills](https://img.shields.io/badge/Standard-SKILL.md-blueviolet.svg)](https://agentskills.io/)
[![Platform](https://img.shields.io/badge/Targets-Windows_10_%7C_Ubuntu-lightgrey.svg)](#developer-workstation-setup)

[English](./README.md) · [简体中文](./README.zh-CN.md) · [Agent Deploy Runbook](./docs/agent-deploy-runbook.md) · [Batch Delta Runbook](./docs/agent-import-batch-delta.md) · [Developer Quickstart](./docs/developer-quickstart.md) · [Changelog](./CHANGELOG.md) · [PoC Runbook](./docs/poc-runbook.md) · [Glossary](./GLOSSARY.md) · [ADRs](./docs/adr/)

</div>

---

## Why This Project?

Running AI Coding Agents (Claude Code, Cursor, Codex, OpenCode, Cline, Windsurf, etc.) inside an **air-gapped intranet** creates three immediate friction points when teams try to share reusable `SKILL.md` packages:

1. **No public registry access** — developers cannot run `npx skills` or `npm install -g` against `npmjs.org` or public GitHub.
2. **Untrusted skills are a supply-chain risk** — internal skills often bundle helper scripts and prompts that need automated security auditing before teammates install them.
3. **Fragmented local paths & credentials** — teams need SSO login (OIDC), private CA trust injection, and one predictable install directory (`~/.agents/skills`).

**Air-Gap Skill Marketplace** solves this end-to-end by packaging [`iflytek/skillhub`](https://github.com/iflytek/skillhub) (`v0.2.29`) together with air-gapped **Verdaccio** (npm) and **`pypiserver`** (PyPI) mirrors, a catalog-driven periodic batch delta sync (`online/skills-catalog.txt` → `sync-batch-delta.ps1` → `import-batch-delta.sh`), Authentik OIDC templates, internal OpenAI-compatible LLM security scanning, private CA truststore automation, cross-platform client bootstrap scripts, and an isolated local sandbox to verify everything before crossing the air gap.

---

## Architecture

```mermaid
flowchart LR
    subgraph Online["Internet Staging Machine"]
        EB["export-bundle.{ps1,sh}"]
        SB["sync-batch-delta.ps1<br/>(skills-catalog.txt)"]
        SD["sync-deps.{ps1,sh}"]
        VS["Staging Verdaccio +<br/>Docker pip download"]
        SB --> SD
        SD --> VS
    end

    subgraph Transfer["Air-Gap Transfer"]
        OB["Offline Bundle / Batch Delta<br/>Images + Skills + npm + PyPI + SHA256"]
    end

    subgraph Intranet["Air-Gapped Intranet"]
        subgraph Stack["Docker Compose Stack (1xxxx ports)"]
            WEB["SkillHub Web (:18088)"]
            SRV["SkillHub Server (:18080)<br/>(Local FS, 20k files)"]
            SCN["Skill Scanner<br/>(YARA + LLM)"]
            DB[("PostgreSQL 16 (:15432)<br/>+ Redis 7 (:16379)")]
            VER["Offline Verdaccio (:14873)<br/>(no uplinks)"]
            PYP["Offline pypiserver (:18081)<br/>(simple-dir, no fallback)"]
            WEB --> SRV
            SRV --> DB
            SRV --> SCN
        end

        SSO["Authentik SSO<br/>(OIDC)"]
        LLM["Internal LLM<br/>(OpenAI-compatible /v1)"]
        DEV["Developer Workstation<br/>CLI -> ~/.agents/skills"]

        SRV -. "OIDC Login" .-> SSO
        SCN -. "Security Scan" .-> LLM
        DEV -- "npm install -g CLI" --> VER
        DEV -- "pip install deps" --> PYP
        DEV -- "publish / search / install" --> WEB
    end

    EB --> OB
    SB --> OB
    VS --> OB
    OB -- "import-bundle / import-batch-delta" --> Stack
```

---

## Key Features

| Capability | What's Included |
|---|---|
| **One-Click Offline Bundle** | Pulls 7 pinned `linux/amd64` Docker images (`skillhub-server`, `skillhub-web`, `skillhub-scanner`, `postgres:16-alpine`, `redis:7-alpine`, `verdaccio:6`, `pypiserver:v2.3.2`), pre-warms `@astron-team/skillhub` + npm/PyPI deps (`Python 3.12/3.13` × Windows/Linux), and generates `MANIFEST.txt` & `SHA256SUMS.txt`. |
| **Periodic Batch Delta Sync** | Maintain a single URL catalog (`online/skills-catalog.txt`); `sync-batch-delta.ps1` tracks commit & dependency-list watermarks, auto-detects single Skills vs Suites, auto-harvests `requirements.txt` / `package.json` deps, and packs ONE transfer archive imported idempotently via `deploy/scripts/import-batch-delta.sh`. |
| **Incremental npm & PyPI Sync** | Maintain persistent online staging directories; harvest new CLI tools, MCP servers, or compiled Python wheels on demand and export unified timestamped delta archives (`sync-deps.{ps1,sh}` → `import-deps.sh`). |
| **Isolated Local Sandbox** | `deploy/scripts/local-test.ps1` boots a fully isolated test stack (`skill-marketplace-local-test`) using your actual exported Verdaccio & PyPI bundles and runs automated HTTP + offline `npm view` / `pypiserver` smoke checks before air-gap transfer. |
| **Authentik OIDC & Private CA Ready** | Dedicated `deploy/oidc.env.example` for Authentik OIDC (loaded cleanly via optional `env_file`) plus `deploy/scripts/build-truststore.sh` to inject your intranet root CA into both the JVM `cacerts` and Python `ca-bundle.pem` offline. |
| **Internal LLM Security Scan** | Wires `skillhub-scanner` (Cisco AI Skill Scanner + YARA rules + LLM-as-a-judge) directly to your intranet OpenAI-compatible `/v1/chat/completions` endpoint, with synthetic benign & malicious canary fixtures to prove detection works. |
| **Universal Agent Directory** | Cross-platform developer setup scripts (`setup-client.ps1` / `setup-client.sh`) configure npm & pip mirrors, install `@astron-team/skillhub`, persist BOM-free `~/.skillhub/config.json`, and target `~/.agents/skills` (plus optional `./.agents/skills`). |

---

## Quick Start

### 1. Build the Offline Bundle (Internet-Connected Machine)

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File .\online\export-bundle.ps1
```

**macOS / Linux (Bash):**
```bash
./online/export-bundle.sh
```

This creates `dist/skillhub-offline-bundle-v0.2.29/` containing:
- `docker-images-v0.2.29.tar.gz` — all 7 pinned container images (including `verdaccio:6` and `pypiserver:v2.3.2`)
- `verdaccio-storage-full.tar.gz` — pre-warmed offline npm mirror storage (`@astron-team/skillhub` + dependencies)
- `pypi-packages-full.tar.gz` — offline wheels for Python 3.12/3.13 on Windows x64 and Linux x64 (glibc 2.28+)
- `skill-marketplace-files.tar.gz` — deployment manifests, scripts, docs, and seed skills
- `MANIFEST.txt` & `SHA256SUMS.txt`

### 2. Verify Locally Before Air-Gap Transfer (Optional, Windows)

Spin up an isolated test instance right on your online machine (never touches `deploy/.env` or production data):

```powershell
# Start isolated test stack using the exported Verdaccio archive
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action up

# Run automated health + offline npm mirror smoke checks
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action smoke

# Open http://localhost:18088 (bootstrap admin: admin / ChangeMe!2026)
# When done, remove test containers and temporary volumes:
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action clean
```

### 3. Import & Deploy Inside the Air-Gapped Intranet

Transfer `dist/skillhub-offline-bundle-v0.2.29/` into your intranet server, then run:

```bash
mkdir -p /opt/airgap-skill-marketplace
tar -xzf /path/to/skillhub-offline-bundle-v0.2.29/skill-marketplace-files.tar.gz -C /opt/airgap-skill-marketplace
cd /opt/airgap-skill-marketplace

# Verify SHA256, load Docker images, import Verdaccio storage, initialize deploy/.env
./deploy/scripts/import-bundle.sh /path/to/skillhub-offline-bundle-v0.2.29
```

Next:
1. Edit `deploy/.env` (`SKILLHUB_PUBLIC_BASE_URL`, `POSTGRES_PASSWORD`, `SKILL_SCANNER_LLM_*`).
2. Copy `deploy/oidc.env.example` → `deploy/oidc.env` and configure your **Authentik OIDC** credentials.
3. *(Optional)* If using an intranet private CA, place your root CA at `deploy/certs/internal-ca.crt`, run `./deploy/scripts/build-truststore.sh`, and uncomment the CA variables in `deploy/.env`.
4. Launch the stack:
   ```bash
   docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d
   ```

### 4. Developer Workstation Setup

Developers only need Node.js (v18+) and network reachability to your intranet SkillHub & Verdaccio endpoints.

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File .\client\setup-client.ps1 `
  -SkillHubUrl "https://skillhub.internal.example.com" `
  -NpmRegistry "http://192.0.2.10:14873" `
  -PypiIndexUrl "http://192.0.2.10:18081/simple/"
```

**macOS / Linux (Bash):**
```bash
./client/setup-client.sh \
  --skillhub-url "https://skillhub.internal.example.com" \
  --npm-registry "http://192.0.2.10:14873" \
  --pypi-index-url "http://192.0.2.10:18081/simple/"
```

*(Pass `-CaCert` / `--ca-cert` if your intranet HTTPS endpoints use a private CA.)*

Daily developer workflow:
```bash
# Authenticate via Authentik SSO (OAuth Device Flow)
skillhub login

# Discover and install skills into the universal ~/.agents/skills directory
skillhub search ""
skillhub install team/code-review-checklist --dir ~/.agents/skills

# Or install into the current repository only
skillhub install team/code-review-checklist --dir ./.agents/skills

# Publish a new skill and track updates
skillhub publish ./my-skill --namespace team
skillhub outdated --dir ~/.agents/skills
skillhub upgrade team/code-review-checklist --dir ~/.agents/skills
```

---

## Periodic Batch Delta Sync (Skills + Suites + Dependencies)

Instead of exporting and importing Skills one by one, track all desired GitHub Skill repositories (both single Skills and multi-Skill Suites) and local custom Skills in **`online/skills-catalog.txt`**, then sync periodically in two commands:

1. **Online machine** — append new GitHub URLs to `online/skills-catalog.txt` (or pass `-Add`) and build ONE unified delta archive containing only NEW/UPDATED Skills/Suites plus any auto-discovered npm/Python dependencies:
   ```powershell
   # Add a new GitHub Skill repo and sync immediately
   powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -Add "https://github.com/owner/my-skill.git"

   # Or run periodically (weekly / monthly) against everything in online/skills-catalog.txt
   powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1
   ```
   Output: `dist/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz` (+ `.sha256`).
   Archive names and SkillHub versions use Asia/Shanghai time (UTC+8). Versions use three numeric SemVer components, `YYYYMMDD.HHMMSS.milliseconds`. For example, `20261209.91308.42` means 2026-12-09 09:13:08.042. SemVer omits leading zeroes from the time and milliseconds. Single Skills and Suites in a batch share its version, and the manifest records their upstream commits.

2. **Intranet Ubuntu server** — transfer that single `.tar.gz` and run ONE idempotent command (or hand it to your intranet Coding Agent with [`docs/agent-import-batch-delta.md`](./docs/agent-import-batch-delta.md)):
   ```bash
   ./deploy/scripts/import-batch-delta.sh /tmp/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz
   ```
   Automatically verifies SHA256, merges npm/PyPI wheels, publishes new single Skills (skipping already-published versions), auto-adapts existing Suites (`CREATE` → `UPDATE` with `baseVersion`), and runs offline Linux + Windows `pip --dry-run` checks.

---

## Incremental Air-Gap Dependency Sync (npm + Python)

Whenever new npm packages (CLI updates, MCP servers) or Python libraries (Skill helper scripts like `python-docx`, `openpyxl`, `matplotlib`, `pymupdf`) are needed inside the intranet, use the **unified one-command sync**:

1. **Online machine** — add packages to `online/npm-packages.txt` and/or `online/pypi-packages.txt` (or pass inline flags) and build a **single** delta archive (automatically downloads multi-platform Windows + Linux wheels for Python 3.12/3.13 via Docker, no host Python required):
   ```powershell
   # Windows
   powershell -ExecutionPolicy Bypass -File .\online\sync-deps.ps1
   ```
   ```bash
   # Linux / macOS
   ./online/sync-deps.sh
   ```
2. **Intranet server** — transfer that single `dist/deps-delta-*.tar.gz` file and import both npm (Verdaccio) and PyPI (`pypiserver`) in one command:
   ```bash
   ./deploy/scripts/import-deps.sh /path/to/deps-delta-YYYYMMDD-HHMMSS.tar.gz
   ```

*(Developers can configure both mirrors plus SkillHub CLI in one shot by passing `-PypiIndexUrl "http://192.0.2.10:18081/simple/"` / `--pypi-index-url` to `client/setup-client.{ps1,sh}`.)*

---

## Repository Layout

```text
.
├── online/                        # Internet-side packaging & incremental harvesting
│   ├── export-bundle.{ps1,sh}     # Full Offline Bundle builder (7 images + npm + PyPI)
│   ├── sync-batch-delta.ps1       # Periodic ONE-COMMAND batch delta (Skills + Suites + Deps)
│   ├── skills-catalog.txt         # Unified catalog of tracked GitHub/local Skills & Suites
│   ├── sync-deps.{ps1,sh}         # Unified ONE-COMMAND npm + PyPI delta sync
│   ├── sync-npm-delta.{ps1,sh}    # Verdaccio incremental npm harvester
│   ├── sync-pypi-delta.{ps1,sh}   # Multi-platform Docker Python wheel harvester
│   ├── sync-github-skills.ps1     # Legacy Suite-only GitHub tracker
│   ├── npm-packages.txt           # Tracked npm packages
│   ├── pypi-packages.txt          # Tracked Python packages
│   ├── github-skills.txt          # Tracked public GitHub Skill repos (legacy)
│   └── verdaccio-staging.yaml     # Online staging Verdaccio config (with uplinks)
├── deploy/                        # Intranet-side Docker Compose & operations scripts
│   ├── docker-compose.yml         # SkillHub v0.2.29 + Verdaccio + pypiserver (+ optional github-sync)
│   ├── .env.example               # Intranet environment template
│   ├── oidc.env.example           # Authentik OIDC template (optional env_file)
│   ├── nginx/skillhub-proxy.conf.example  # HTTPS reverse proxy template (SkillHub + mirrors)
│   ├── verdaccio/config.yaml      # Strictly air-gapped Verdaccio config (no uplinks)
│   ├── mirror-portal/             # Intranet mirror-portal homepage (:18089, zero extra image)
│   ├── certs/README.md            # Private CA truststore guide
│   └── scripts/
│       ├── import-bundle.sh       # Intranet full Offline Bundle importer
│       ├── import-batch-delta.sh  # Periodic ONE-COMMAND batch importer (Deps + Skills + Suites)
│       ├── import-deps.sh         # Unified ONE-COMMAND npm + PyPI delta importer
│       ├── import-npm-delta.sh    # Intranet Verdaccio storage merger
│       ├── import-pypi-delta.sh   # Intranet pypiserver wheel importer
│       ├── import-suite-bundle.{sh,ps1}  # Idempotent Suite Bundle auto-importer
│       ├── backup.sh / restore.sh # Ubuntu automated backup & verified restore
│       ├── build-truststore.sh    # Offline JVM cacerts + Python ca-bundle builder
│       └── local-test.ps1         # Isolated local sandbox & smoke-test harness
├── client/                        # Cross-platform developer workstation setup & packaging
│   ├── setup-client.ps1           # Windows 10 PowerShell bootstrap (CLI + npm + pip + CA)
│   ├── setup-client.sh            # Ubuntu / Linux Bash bootstrap (CLI + npm + pip + CA)
│   ├── pack-suite-bundle.ps1      # Package a folder of Skills into a SkillHub Suite Bundle ZIP
│   └── pack-suite-bundle.sh       # Ubuntu / Linux Suite Bundle packager
├── skills/                        # Cold-start seed skills & PoC test fixtures
│   ├── seed/                      # Authoring guide, code review, git commit skills
│   └── poc-test/                  # Benign skill + synthetic security-scanner canary
├── docs/
│   ├── agent-deploy-runbook.md           # Step-by-step runbook executable by an intranet Coding Agent
│   ├── agent-import-batch-delta.md       # Reusable intranet Agent runbook for periodic batch deltas
│   ├── agent-deploy-troubleshooting.md   # On-demand troubleshooting reference for the deploy agent
│   ├── developer-quickstart.md           # One-page Windows 10 / Ubuntu developer quickstart
│   ├── poc-runbook.md                    # 5-point PoC Go/No-Go verification runbook (ZH)
│   └── adr/                              # Architecture Decision Records (0001-0003)
├── .github/workflows/ci.yml       # Automated syntax, Compose & desensitization CI
├── CHANGELOG.md                   # Release history
├── VERSION                        # Current marketplace release version
└── GLOSSARY.md                    # Ubiquitous domain language
```

---

## Documentation & Governance

- **[Agent Deployment Runbook](./docs/agent-deploy-runbook.md)** — Full intranet Ubuntu deployment & operations runbook executable by an AI Coding Agent.
- **[Agent Periodic Batch Import Runbook](./docs/agent-import-batch-delta.md)** — Reusable intranet Agent runbook for importing `skillhub-batch-delta-*.tar.gz` archives.
- **[GLOSSARY.md](./GLOSSARY.md)** — Canonical domain terminology (`Skill`, `Skill Marketplace`, `Security Scan`, `Team Namespace`, `Global Scope`, `Promotion`, `Offline Bundle`, `Artifact Mirror`).
- **[ADR-0001](./docs/adr/0001-adopt-skillhub-via-offline-poc.md)** — Why we adopt `iflytek/skillhub` via a time-boxed offline PoC before considering a custom Git-native build.
- **[ADR-0002](./docs/adr/0002-offline-verdaccio-sync-for-cli-and-deps.md)** — Why we pair an air-gapped Verdaccio mirror with incremental online-to-offline storage sync.
- **[ADR-0003](./docs/adr/0003-offline-pypiserver-and-unified-deps-sync.md)** — Why we add an air-gapped `pypiserver` with multi-platform Docker wheel harvesting and unified `sync-deps`/`import-deps`.
- **[PoC Runbook](./docs/poc-runbook.md)** — Step-by-step 5-point Go/No-Go acceptance checklist and air-gap troubleshooting matrix.

---

## Acknowledgements

- Powered by [`iflytek/skillhub`](https://github.com/iflytek/skillhub) (Apache 2.0), [`verdaccio/verdaccio`](https://github.com/verdaccio/verdaccio), and [`pypiserver/pypiserver`](https://github.com/pypiserver/pypiserver).

## License

Licensed under the [Apache License 2.0](./LICENSE).
