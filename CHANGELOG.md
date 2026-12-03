# Changelog

All notable changes to **Air-Gap Skill Marketplace** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
