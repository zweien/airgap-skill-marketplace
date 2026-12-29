# Changelog

All notable changes to **Air-Gap Skill Marketplace** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and release numbers use [SemVer](https://semver.org/spec/v2.0.0.html) syntax.

## [20261229.162727.607] - 2026-12-29

### Added

- Unified IDRL catalog for npm, Python, public Skills, Suites and DSH plugins, including versioned install commands and links to upstream details.
- Public category rankings, top ten lists and version-level download counts where available. SkillHub supplies Skill downloads and Suite installs. DSH plugins share their npm package counts.
- Dependency requests, batch collection and offline import, plus executable ZIP updates with verification, preflight checks and rollback.
- Windows and Linux x64 setup for uv and uvx with persistent user settings, CPython 3.10 through 3.14 mirror support and pinned Windows project dependencies.

### Changed

- The download gateway reuses the existing web image and registry ports. Schedule a brief maintenance window for the [ranking upgrade](./online/download-update.md). npm and Python counts start when the gateway is enabled.

## [20261209.70528.203] - 2026-12-09

### Changed

- The SkillHub scanner accepts up to 20,000 files per ZIP upload, matching the marketplace publish limit.
- The Huashu Art Motion bundle includes the upstream tests and showcase media again.

## [20261209.10253.444] - 2026-12-09

### Added

- Six catalog entries for Nuwa (`huashu-nuwa`), Huashu Design, Huashu Art Motion, Huashu Motion, Darwin Skill, and Huashu Excel, plus their npm and PyPI dependencies.

### Changed

- Batch and tracked GitHub Suite versions use Asia/Shanghai dates and times. Batch manifests record the full source commit.
- Windows staging harvests npm packages for Windows and Linux x64. Python harvesting supports manylinux wheels through glibc 2.28.
- The Art Motion archive omits upstream tests and showcase media to stay within the 500-file scanner limit.

## [0.3.2] - 2026-12-08

### Fixed
- **Verdaccio Web UI Package Visibility (`deploy/scripts/import-npm-delta.sh`)**: Automatically rebuilds `.verdaccio-db.json` (`"list"`) for all directories containing both `package.json` and `*.tgz` after extracting offline npm deltas (while preserving the intranet `.verdaccio-db.json` secret and `htpasswd`), so upstream-cached packages appear in the Verdaccio Web UI homepage instead of showing empty.
- **Large (>500-file) Skill CLI Install (`client/setup-client.{ps1,sh}`)**: Automatically raises the hardcoded `MAX_ZIP_ENTRIES = 500` extraction limit in `@astron-team/skillhub`'s `dist/index.js` to `20000` (matching the server's `SKILLHUB_PUBLISH_MAX_FILE_COUNT`), fixing `Error: unexpected failure` when running `skillhub install ppt-master`.
- **Chinese / Non-ASCII Windows 10 Usernames (`client/setup-client.ps1`)**: Resolves `@astron-team/skillhub`'s `dist\index.js` via native Unicode PowerShell/.NET APIs (`Get-Command skillhub.cmd`, `$env:APPDATA`) and UTF-8 `[Console]::OutputEncoding` fallback instead of decoding `npm.cmd root -g` through PowerShell 5.1's default GBK/OEM codepage.

## [0.3.1] - 2026-12-07

### Fixed & Hardened
- **Line-Ending & Archive Hygiene (`.gitattributes`, `online/export-bundle.{ps1,sh}`, `deploy/scripts/*.sh`)**: Enforced LF on `*.example`, `*.conf`, `*.md`, `*.txt`, and `VERSION`; stripped `\r` defensively when sourcing `deploy/.env`; excluded local `.env`, `oidc.env`, private certs, and mirror caches from `skill-marketplace-files.tar.gz` while including `CHANGELOG.md` and `VERSION`.
- **Suite & Batch Importer Hardening (`deploy/scripts/import-suite-bundle.{sh,ps1}`, `import-batch-delta.sh`)**: Fixed Bash `IFS` whitespace-collapse bug when `warningDigest` is empty; passed admin credentials via environment variables (`SKILLHUB_ADMIN_PASSWORD`) instead of CLI `--password` arguments; added HTTP 429 retry to `/confirm` and brought `import-suite-bundle.ps1` to full parity (`MaxRounds=25`, `6s` backoff, 429 retry, env fallbacks); added unpublished-draft hint on Suite coordinate conflict.
- **Unbumped `SKILL.md` & Same-Day Sync Collision Prevention (`online/sync-batch-delta.ps1`, `sync-github-skills.ps1`)**: Appended `-g<shortSha>` to Suite versions (`1.0.YYYYMMDD-g<sha>`) and auto-suffixed single-Skill ZIP `SKILL.md` versions when upstream commits change without bumping `version:`, preventing silent `[SKIP]` on intranet import; preserved version constraints when merging into `online/pypi-packages.txt`.
- **Cross-Platform Portability & Local Sandbox Ports**: Replaced GNU-only `find -printf` in `online/sync-pypi-delta.sh` for macOS compatibility; explicitly set `-Encoding UTF8` / LF writes across PowerShell 5.1 scripts; aligned `deploy/scripts/local-test.ps1` defaults to `18088/18080/14873/18081`; expanded `.github/workflows/ci.yml` desensitization guard.

## [0.3.0] - 2026-12-07

### Added
- **Periodic Batch Delta Sync (`online/skills-catalog.txt` + `online/sync-batch-delta.ps1` + `deploy/scripts/import-batch-delta.sh`)**: Unified catalog-driven incremental sync that auto-detects single Skills vs multi-Skill Suites, tracks Git/content & dependency-list watermarks, auto-discovers `requirements.txt` / `package.json`, packs ONE transfer archive (`dist/skillhub-batch-delta-*.tar.gz`), and imports idempotently into the intranet (including automatic `CREATE → UPDATE` Suite adaptation and dual-platform offline `pip --dry-run` verification).
- **Reusable Intranet Agent Batch Runbook (`docs/agent-import-batch-delta.md`)**: Single self-contained runbook for air-gapped Ubuntu Coding Agents to execute every future periodic batch delta archive automatically.
- **Large Icon-Rich Skill Support (`hugohe3/ppt-master` v6.10.1)**: Raised `SKILLHUB_PUBLISH_MAX_FILE_COUNT` default to `20000`, raised `SKILLHUB_RATELIMIT_CATEGORIES_PUBLISH_AUTHENTICATED` default to `120`, and added all 19 `ppt-master` Python dependencies to `online/pypi-packages.txt`.

### Changed
- **Dedicated `1xxxx` Host Port Range**: Migrated default intranet host ports to `18088` (Web), `18080` (API), `14873` (Verdaccio), `18081` (pypiserver), `15432` (PostgreSQL), and `16379` (Redis) to prevent collisions with common services.
- **Python 3.12 / 3.13 Wheel Matrix**: Aligned default `online/sync-pypi-delta.{ps1,sh}` target matrix to `Python 3.12, 3.13` × `win_amd64, manylinux2014_x86_64` (matching Ubuntu 24.04 & Windows 10 Python 3.13 environments).
- **Idempotent Suite Importer Resilience (`deploy/scripts/import-suite-bundle.sh`)**: Raised default `MAX_ROUNDS` to `25`, increased `REPREVIEW_REQUIRED` backoff to `6s`, and added automatic HTTP 429 rate-limit retry.

### Fixed
- **Windows PowerShell 5.1 UTF-8 BOM in `~/.skillhub/config.json`**: Updated `client/setup-client.ps1` to write BOM-free UTF-8 and strip existing BOMs so `skillhub login` / `list` / `whoami` never fail with `Error: unexpected failure`.
- **`pypiserver` Stale Simple Index Cache**: Switched `pypiserver` to `--backend simple-dir` in `deploy/docker-compose.yml` and added automatic container refresh in `deploy/scripts/import-pypi-delta.sh` so newly imported `.whl` deltas appear immediately.

## [0.2.0] - 2026-12-03

### Added
- **Ubuntu 22.04 LTS Compatibility (Python 3.10–3.12)**: Extended default PyPI multi-platform binary wheel harvesting matrix in `online/sync-pypi-delta.{ps1,sh}` to `Python 3.10, 3.11, 3.12` × `win_amd64, manylinux2014_x86_64` to cover Windows 10, Ubuntu 22.04, and Ubuntu 24.04 out of the box.
- **Intranet HTTPS Reverse Proxy Template (`deploy/nginx/skillhub-proxy.conf.example`)**: Production-ready Nginx reverse proxy covering SkillHub (Web + API + SSE `proxy_buffering off` + `client_max_body_size 120m` + `X-Forwarded-Proto`), Verdaccio, and `pypiserver`.
- **Ubuntu Backup & Restore Automation (`deploy/scripts/backup.sh`, `deploy/scripts/restore.sh`)**: Full backup and verified `--yes` restore for PostgreSQL (`pg_dump`), `skillhub_storage` volume (preserving UID/GID `100:101`), runtime configs, and optional mirror data, with SHA256 verification and rolling retention.
- **Idempotent Suite Bundle Auto-Importer (`deploy/scripts/import-suite-bundle.{sh,ps1}`)**: Automates `preview → confirm → poll → retry on REPREVIEW_REQUIRED` for large multi-skill Suite Bundles using either API Token or local admin login.
- **Developer Quickstart & GitHub Actions CI**: Added one-page Windows 10 / Ubuntu developer quickstart ([docs/developer-quickstart.md](./docs/developer-quickstart.md)) and automated CI (`.github/workflows/ci.yml`) checking LF endings, Bash/ShellCheck, PowerShell AST, Docker Compose configs, `SKILL.md` frontmatter, and desensitization guardrails.

## [0.1.0] - 2026-12-03

### Added
- **Turnkey Air-Gapped Stack (`deploy/`)**:
  - Single-node Docker Compose orchestrating `iflytek/skillhub` (`v0.2.29`, Local FS storage with `storage-permissions` init container), PostgreSQL 16, Redis 7, air-gapped **Verdaccio 6** (npm mirror, no uplinks), and air-gapped **`pypiserver` `v2.3.2`** (`--disable-fallback` read-only PyPI mirror).
  - Dedicated Authentik OIDC template (`deploy/oidc.env.example`) loaded via optional `env_file` and offline private CA truststore builder (`deploy/scripts/build-truststore.sh`) for JVM `cacerts` + Python `ca-bundle.pem`.
  - Built-in `skill-scanner` wiring for internal OpenAI-compatible `/v1/chat/completions` LLMs.
  - Enabled Skill Suite Bundle import confirmation (`SKILLHUB_SUITE_BUNDLE_CONFIRMATION_ENABLED=true`) and optional `github-sync` Compose profile for internet-connected staging hosts.
- **Unified Online Packaging & Incremental Air-Gap Sync (`online/`)**:
  - Cross-platform full Offline Bundle builders (`export-bundle.ps1` / `export-bundle.sh`) producing pinned container tarballs, pre-warmed Verdaccio + PyPI archives, repo files, `MANIFEST.txt`, and `SHA256SUMS.txt`.
  - Unified one-command dependency sync (`sync-deps.ps1` / `sync-deps.sh`) + intranet one-command importer (`deploy/scripts/import-deps.sh`), combining npm deltas and multi-platform Docker-harvested Python wheels (`win_amd64` + `manylinux2014_x86_64` × Python 3.11 / 3.12).
  - Air-gap public GitHub Skill repository tracker (`sync-github-skills.ps1` + `github-skills.txt`) that rebuilds Suite Bundle ZIPs whenever upstream commits change.
- **Developer Workstation Bootstrap & Suite Tooling (`client/`)**:
  - Windows PowerShell (`setup-client.ps1`, compatible with default ExecutionPolicy via `npm.cmd`) and macOS/Linux Bash (`setup-client.sh`) scripts configuring `@astron-team/skillhub`, intranet npm & PyPI mirrors, private CA trust, `~/.skillhub/config.json`, and universal `~/.agents/skills`.
  - Cross-platform Skill Suite Bundle packagers (`pack-suite-bundle.ps1` / `pack-suite-bundle.sh`) generating POSIX-compliant ZIP archives with `SUITE.yaml`.
- **Local Verification, Seed Skills & Documentation (`skills/`, `docs/`)**:
  - Isolated local sandbox & smoke-test harness (`deploy/scripts/local-test.ps1`) verifying Web, API, Scanner, offline Verdaccio, and offline `pypiserver`.
  - Cold-start seed Skills (`internal-skill-authoring`, `code-review-checklist`, `git-commit-conventions`) and PoC benign + synthetic malicious canary fixtures.
  - Domain glossary (`GLOSSARY.md`), 3 Architecture Decision Records (`docs/adr/0001`–`0003`), and 5-point PoC Go/No-Go runbook (`docs/poc-runbook.md`).
