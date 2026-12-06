<div align="center">

# Air-Gap Skill Marketplace

**面向纯内网（无互联网）环境的 Agent Skill 市场一键离线打包、依赖增量同步与客户端适配方案。**

[![CI](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml/badge.svg)](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zweien/airgap-skill-marketplace?display_name=tag&color=blue)](https://github.com/zweien/airgap-skill-marketplace/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](./LICENSE)
[![SkillHub](https://img.shields.io/badge/iflytek%2Fskillhub-v0.2.29-2ea44f.svg)](https://github.com/iflytek/skillhub)
[![Verdaccio](https://img.shields.io/badge/npm_Mirror-Verdaccio_6-4b5e40.svg)](https://verdaccio.org/)
[![pypiserver](https://img.shields.io/badge/PyPI_Mirror-pypiserver_2.3.2-3776ab.svg)](https://github.com/pypiserver/pypiserver)
[![Agent Skills](https://img.shields.io/badge/Standard-SKILL.md-blueviolet.svg)](https://agentskills.io/)
[![Platform](https://img.shields.io/badge/Targets-Windows_10_%7C_Ubuntu-lightgrey.svg)](#4-研发本机一键初始化)

[English](./README.md) · [简体中文](./README.zh-CN.md) · [Agent 自动部署手册](./docs/agent-deploy-runbook.md) · [研发速查手册](./docs/developer-quickstart.md) · [更新日志](./CHANGELOG.md) · [PoC 验收手册](./docs/poc-runbook.md) · [领域术语表](./GLOSSARY.md) · [架构决策记录](./docs/adr/)

</div>

---

## 为什么需要这个项目？

在**无互联网的内网研发环境**里落地 AI Coding Agent（Claude Code、Cursor、Codex、OpenCode、Cline、Windsurf 等）并让团队共享可复用的 `SKILL.md` 资产，通常会遇到 3 个现实痛点：

1. **客户端与依赖无法直连外网** — 研发无法直接通过 `npmjs.org` 或 GitHub 安装 Skill CLI 与工具依赖。
2. **Skill 存在供应链安全风险** — Skill 包往往附带 Prompt 指令和执行脚本，上架前需要静态规则 + 内网大模型自动审查。
3. **身份、证书与安装目录碎片化** — 需要无缝对接内网 SSO（Authentik OIDC）、内网私有 CA 证书，并统一安装到通用目录 `~/.agents/skills`。

本项目围绕开源企业级 Skill 注册中心 [`iflytek/skillhub`](https://github.com/iflytek/skillhub)（锁定 `v0.2.29`），提供开箱即用的**外网全量/增量打包脚本 + 内网离线 Docker Compose（含纯离线 Verdaccio npm 镜像）+ 私有 CA 信任注入 + 双端研发初始化脚本 + 本机隔离测试沙箱**，帮助团队在导入内网前先在外网本机完整验证。

---

## 整体架构

```mermaid
flowchart LR
    subgraph Online["外网跳板机 / 构建机"]
        EB["export-bundle.{ps1,sh}"]
        SD["sync-deps.{ps1,sh}"]
        VS["Staging Verdaccio +<br/>Docker pip download"]
        SD --> VS
    end

    subgraph Transfer["跨网摆渡"]
        OB["Offline Bundle / 合并增量包<br/>镜像 + npm + PyPI + SHA256"]
    end

    subgraph Intranet["纯内网环境（无外网）"]
        subgraph Stack["单机 Docker Compose"]
            WEB["SkillHub Web"]
            SRV["SkillHub Server<br/>(Local FS 存储)"]
            SCN["Skill Scanner<br/>(YARA + 内网大模型)"]
            DB[("PostgreSQL 16<br/>+ Redis 7")]
            VER["离线 Verdaccio<br/>(禁用 uplinks)"]
            PYP["离线 pypiserver<br/>(--disable-fallback)"]
            WEB --> SRV
            SRV --> DB
            SRV --> SCN
        end

        SSO["Authentik SSO<br/>(OIDC)"]
        LLM["内网大模型<br/>(OpenAI 兼容 /v1)"]
        DEV["研发本机 Coding Agent<br/>默认 ~/.agents/skills"]

        SRV -. "OIDC 单点登录" .-> SSO
        SCN -. "上架安全扫描" .-> LLM
        DEV -- "npm install -g CLI" --> VER
        DEV -- "pip install 依赖" --> PYP
        DEV -- "publish / search / install" --> WEB
    end

    EB --> OB
    VS --> OB
    OB --> Stack
```

---

## 核心特性

| 能力 | 说明 |
|---|---|
| **一键构建全量离线包** | 支持 Windows（PowerShell）与 Linux/macOS（Bash），自动拉取锁定版本的 `linux/amd64` 镜像、预热 `@astron-team/skillhub` 及全部传递依赖，并输出 `MANIFEST.txt` 与 Linux 兼容的 `SHA256SUMS.txt`。 |
| **外网到内网 npm 增量同步** | 外网维护持久化 Staging Verdaccio 目录；按需提取新 CLI / MCP Server / Node 依赖，按时间戳自动导出变动包的完整 `package.json` 元数据 + 新增 `.tgz`，内网一键原子合并重载。 |
| **本机隔离测试沙箱** | `deploy/scripts/local-test.ps1` 直接加载刚打出的离线 Verdaccio 归档启动独立测试栈（不污染 `deploy/.env`），自动执行 Web / API / Scanner / 离线 `npm view` 冒烟校验。 |
| **Authentik OIDC 与私有 CA 开箱支持** | 独立的 `deploy/oidc.env.example`（通过可选 `env_file` 注入，避免空值阻塞启动），并内置离线 `build-truststore.sh` 自动生成 JVM `cacerts` 与 Python `ca-bundle.pem`。 |
| **内网大模型安全审查** | 将 `skillhub-scanner`（Cisco AI Skill Scanner + YARA + LLM 审查）直接接入内网 OpenAI 兼容 `/v1/chat/completions` 接口，随仓附带正常测试包与合成恶意金丝雀用于验收。 |
| **跨平台研发一键上手** | 提供 Windows（`setup-client.ps1`，兼容默认 ExecutionPolicy 调用 `npm.cmd`）与 macOS/Linux（`setup-client.sh`）脚本，自动配置内网源、安装 CLI、写入 `~/.skillhub/config.json` 并默认指向 `~/.agents/skills`。 |

---

## 快速开始

### 1. 外网制作首次全量离线包

**Windows (PowerShell)：**
```powershell
powershell -ExecutionPolicy Bypass -File .\online\export-bundle.ps1
```

**macOS / Linux (Bash)：**
```bash
./online/export-bundle.sh
```

执行后在 `dist/skillhub-offline-bundle-v0.2.29/` 下生成：
- `docker-images-v0.2.29.tar.gz` — 6 个锁定版本的容器镜像
- `verdaccio-storage-full.tar.gz` — 预热好的离线 npm 仓库数据（含 `@astron-team/skillhub` 及全部传递依赖）
- `skill-marketplace-files.tar.gz` — 部署编排、脚本、文档与冷启动种子 Skill
- `MANIFEST.txt` 与 `SHA256SUMS.txt`

### 2. 导入内网前在本机验证（可选，Windows）

```powershell
# 启动独立测试栈（自动解压离线包里的 Verdaccio 存储）
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action up

# 执行自动化健康检查 + 离线 npm 查询冒烟测试
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action smoke

# 浏览器访问 http://localhost:8088（初始管理员：admin / ChangeMe!2026）
# 验证完成后一键彻底清理测试容器与卷：
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action clean
```

### 3. 内网服务器导入与部署

将 `dist/skillhub-offline-bundle-v0.2.29/` 摆渡到内网服务器后执行：

```bash
mkdir -p /opt/airgap-skill-marketplace
tar -xzf /path/to/skillhub-offline-bundle-v0.2.29/skill-marketplace-files.tar.gz -C /opt/airgap-skill-marketplace
cd /opt/airgap-skill-marketplace

# 校验 SHA256、加载镜像、导入初始 Verdaccio 仓库并生成 deploy/.env（自动生成随机密钥）
./deploy/scripts/import-bundle.sh /path/to/skillhub-offline-bundle-v0.2.29
```

随后按需配置并启动：
1. 编辑 `deploy/.env`（内网域名 `SKILLHUB_PUBLIC_BASE_URL`、数据库密码、内网大模型 `SKILL_SCANNER_LLM_*`）。
2. 复制 `deploy/oidc.env.example` 为 `deploy/oidc.env`，填写 **Authentik OIDC** 参数。
3. *（可选）* 若内网使用私有 CA，将根证书放至 `deploy/certs/internal-ca.crt`，运行 `./deploy/scripts/build-truststore.sh` 并在 `deploy/.env` 中取消注释 CA 变量。
4. 启动全栈服务：
   ```bash
   docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d
   ```

### 4. 研发本机一键初始化

**Windows (PowerShell)：**
```powershell
powershell -ExecutionPolicy Bypass -File .\client\setup-client.ps1 `
  -SkillHubUrl "https://skillhub.internal.example.com" `
  -NpmRegistry "http://192.0.2.10:14873"
```

**macOS / Linux (Bash)：**
```bash
./client/setup-client.sh \
  --skillhub-url "https://skillhub.internal.example.com" \
  --npm-registry "http://192.0.2.10:14873"
```

*(若内网服务使用私有 CA 证书，附加 `-CaCert` / `--ca-cert` 参数即可自动注入 `NODE_EXTRA_CA_CERTS` 与 npm `cafile`。)*

日常研发使用：
```bash
# 通过 Authentik SSO（Device Flow）登录
skillhub login

# 搜索并安装 Skill 到通用全局目录 ~/.agents/skills
skillhub search ""
skillhub install team/code-review-checklist --dir ~/.agents/skills

# 仅安装到当前项目目录 ./.agents/skills
skillhub install team/code-review-checklist --dir ./.agents/skills

# 发布新 Skill / 检查并升级已安装 Skill
skillhub publish ./my-skill --namespace team
skillhub outdated --dir ~/.agents/skills
skillhub upgrade team/code-review-checklist --dir ~/.agents/skills
```

---

## 日常一键增量同步依赖（npm + Python）

当内网需要新增或升级 npm 包（CLI、MCP Server）或 Python 库（如公文套件所需的 `python-docx`、`openpyxl`、`lxml`、`matplotlib`、`pymupdf`）时，只需**外网 1 条命令 + 内网 1 条命令**：

1. **外网机** — 在 `online/npm-packages.txt` 或 `online/pypi-packages.txt` 中追加包名，运行统一提取脚本（PyPI 侧自动通过 Docker 容器跨平台拉取 Windows + Linux × Python 3.11/3.12 二进制 `.whl`，本机无需装 Python），打出**单个合并增量包**：
   ```powershell
   # Windows
   powershell -ExecutionPolicy Bypass -File .\online\sync-deps.ps1
   ```
   ```bash
   # Linux / macOS
   ./online/sync-deps.sh
   ```
2. **内网机** — 只需搬运这 1 个 `dist/deps-delta-*.tar.gz` 文件，一条命令自动识别并导入 Verdaccio 与 `pypiserver`：
   ```bash
   ./deploy/scripts/import-deps.sh /path/to/deps-delta-YYYYMMDD-HHMMSS.tar.gz
   ```

*(研发本机执行 `client/setup-client.{ps1,sh}` 时附带 `-PypiIndexUrl "http://192.0.2.10:18081/simple/"` / `--pypi-index-url` 参数，即可一步配齐 SkillHub CLI + 内网 npm 源 + 内网 pip 源。)*

---

## 仓库目录结构

```text
.
├── online/                        # 外网侧离线打包与增量提取
│   ├── export-bundle.{ps1,sh}     # 全量离线包构建脚本（7 镜像 + npm + PyPI）
│   ├── sync-deps.{ps1,sh}         # 统一一键提取 npm + PyPI 合并增量包
│   ├── sync-npm-delta.{ps1,sh}    # Verdaccio npm 增量依赖提取脚本
│   ├── sync-pypi-delta.{ps1,sh}   # 跨平台 Docker Python wheel 提取脚本
│   ├── sync-github-skills.ps1     # 跨网 GitHub Skill 仓库追踪打包脚本
│   ├── npm-packages.txt           # 需提取的 npm 包清单
│   ├── pypi-packages.txt          # 需提取的 Python 库清单
│   ├── github-skills.txt          # 跟踪的公开 GitHub Skill 仓库清单
│   └── verdaccio-staging.yaml     # 外网 staging Verdaccio 配置
├── deploy/                        # 内网侧 Docker Compose 与运维脚本
│   ├── docker-compose.yml         # SkillHub v0.2.29 + Verdaccio + pypiserver (+ 可选 github-sync)
│   ├── .env.example               # 内网环境变量模板
│   ├── oidc.env.example           # Authentik OIDC 独立环境模板
│   ├── nginx/skillhub-proxy.conf.example  # 内网 HTTPS 反代模板（SkillHub + 双镜像）
│   ├── verdaccio/config.yaml      # 纯离线 Verdaccio 配置（禁用 uplinks）
│   ├── certs/README.md            # 内网私有 CA 证书注入指引
│   └── scripts/
│       ├── import-bundle.sh       # 内网全量离线包导入脚本
│       ├── import-deps.sh         # 内网统一一键导入 npm + PyPI 增量包
│       ├── import-npm-delta.sh    # 内网 Verdaccio 增量合并脚本
│       ├── import-pypi-delta.sh   # 内网 pypiserver 增量导入脚本
│       ├── import-suite-bundle.{sh,ps1}  # 幂等 Suite Bundle 自动导入脚本
│       ├── backup.sh / restore.sh # Ubuntu 自动化备份与校验恢复脚本
│       ├── build-truststore.sh    # 离线构建 JVM cacerts 与 Python ca-bundle
│       └── local-test.ps1         # 本机隔离测试环境与冒烟检查脚本
├── client/                        # 跨平台研发客户端初始化与套件打包脚本
│   ├── setup-client.ps1           # Windows 10 PowerShell 初始化脚本（CLI + npm + pip + CA）
│   ├── setup-client.sh            # Ubuntu / Linux Bash 初始化脚本（CLI + npm + pip + CA）
│   ├── pack-suite-bundle.ps1      # 将一组本地 Skill 目录一键打包为 SkillHub Suite Bundle ZIP
│   └── pack-suite-bundle.sh       # Ubuntu / Linux Suite Bundle 打包脚本
├── skills/                        # 冷启动种子 Skill 与 PoC 验证测试集
│   ├── seed/                      # 内部编写规范、代码审查、提交规范 Skill
│   └── poc-test/                  # 正常验证包 + 安全扫描合成金丝雀
├── docs/
│   ├── agent-deploy-runbook.md           # 可直接交给内网 Coding Agent 逐步执行的部署手册
│   ├── agent-deploy-troubleshooting.md   # Agent 按需读取的排障与回滚参考手册
│   ├── developer-quickstart.md           # 一页纸 Windows 10 / Ubuntu 研发速查手册
│   ├── poc-runbook.md                    # 5 条 PoC Go/No-Go 验收手册与排障速查
│   └── adr/                              # 架构决策记录（0001-0003）
├── .github/workflows/ci.yml       # 自动化语法、Compose 与脱敏门禁 CI
├── CHANGELOG.md                   # 版本更新日志
├── VERSION                        # 当前版本号（0.2.0）
└── GLOSSARY.md                    # 领域术语表
```

---

## 文档与决策记录

- **[PoC 验收手册](./docs/poc-runbook.md)** — 完整的 5 条 Go/No-Go 验收线、Authentik OIDC 配置步骤与内网常见排障表。
- **[GLOSSARY.md](./GLOSSARY.md)** — 项目统一领域术语定义。
- **[ADR-0001](./docs/adr/0001-adopt-skillhub-via-offline-poc.md)** — 为何先通过离线 PoC 采用 `iflytek/skillhub` 而非基于 Gitea 自研。
- **[ADR-0002](./docs/adr/0002-offline-verdaccio-sync-for-cli-and-deps.md)** — 为何采用配对离线 Verdaccio 镜像同步 CLI 与 npm 依赖。
- **[ADR-0003](./docs/adr/0003-offline-pypiserver-and-unified-deps-sync.md)** — 为何增加离线 `pypiserver` 跨平台 wheel 采集与统一一键依赖同步。

## 开源协议

基于 [Apache License 2.0](./LICENSE) 开源。
