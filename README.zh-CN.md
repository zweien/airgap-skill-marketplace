<div align="center">

# Air-Gap Skill Marketplace

[统一资源目录与离线升级](./docs/mirror-portal-update.md) · [检索与安装流程](./docs/mirror-portal-design.md) · [下载排行与统计](./online/download-update.md) · [uv 用户配置与增量升级](./online/uv-user-config.md)

缺少 npm 或 Python 包时可在「依赖申请」提交需求。管理员在「更新管理」汇总导出，外网双击 `online/build-requests.cmd` 采集，回到内网校验导入。详见[申请和导入说明](./docs/mirror-portal-update.md#从页面申请和导入依赖)。

打开镜像站（默认端口 `18089`）即可搜索 npm 包、Python 包、公开 Skill 与套件、DSH 插件，并复制指定版本的安装命令。目录服务复用已有 pypiserver 镜像。日常依赖包导入后自动刷新，门户升级包单独交付。

**面向纯内网（无互联网）环境的 Agent Skill 市场一键离线打包、依赖增量同步与客户端适配方案。**

[![CI](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml/badge.svg)](https://github.com/zweien/airgap-skill-marketplace/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zweien/airgap-skill-marketplace?display_name=tag&color=blue)](https://github.com/zweien/airgap-skill-marketplace/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](./LICENSE)
[![SkillHub](https://img.shields.io/badge/iflytek%2Fskillhub-v0.2.29-2ea44f.svg)](https://github.com/iflytek/skillhub)
[![Verdaccio](https://img.shields.io/badge/npm_Mirror-Verdaccio_6-4b5e40.svg)](https://verdaccio.org/)
[![pypiserver](https://img.shields.io/badge/PyPI_Mirror-pypiserver_2.3.2-3776ab.svg)](https://github.com/pypiserver/pypiserver)
[![Agent Skills](https://img.shields.io/badge/Standard-SKILL.md-blueviolet.svg)](https://agentskills.io/)
[![Platform](https://img.shields.io/badge/Targets-Windows_10_%7C_Ubuntu-lightgrey.svg)](#4-研发本机一键初始化)

[English](./README.md) · [简体中文](./README.zh-CN.md) · [Agent 自动部署手册](./docs/agent-deploy-runbook.md) · [批次增量手册](./docs/agent-import-batch-delta.md) · [研发速查手册](./docs/developer-quickstart.md) · [更新日志](./CHANGELOG.md) · [PoC 验收手册](./docs/poc-runbook.md) · [领域术语表](./GLOSSARY.md) · [架构决策记录](./docs/adr/)

</div>

---

## 为什么需要这个项目？

在**无互联网的内网研发环境**里落地 AI Coding Agent（Claude Code、Cursor、Codex、OpenCode、Cline、Windsurf 等）并让团队共享可复用的 `SKILL.md` 资产，通常会遇到 3 个现实痛点：

1. **客户端与依赖无法直连外网** — 研发无法直接通过 `npmjs.org` 或 GitHub 安装 Skill CLI 与工具依赖。
2. **Skill 存在供应链安全风险** — Skill 包往往附带 Prompt 指令和执行脚本，上架前需要静态规则 + 内网大模型自动审查。
3. **身份、证书与安装目录碎片化** — 需要无缝对接内网 SSO（Authentik OIDC）、内网私有 CA 证书，并统一安装到通用目录 `~/.agents/skills`。

本项目围绕开源企业级 Skill 注册中心 [`iflytek/skillhub`](https://github.com/iflytek/skillhub)（锁定 `v0.2.29`），提供开箱即用的**外网全量/周期批次增量打包脚本（单 Skill + 多 Skill 套件 + 自动依赖采集）+ 内网离线 Docker Compose（含纯离线 Verdaccio npm 与 `pypiserver` PyPI 双镜像）+ 私有 CA 信任注入 + 双端研发初始化脚本 + 本机隔离测试沙箱**，帮助团队在导入内网前先在外网本机完整验证。

---

## 整体架构

```mermaid
flowchart LR
    subgraph Online["外网跳板机 / 构建机"]
        EB["export-bundle.{ps1,sh}"]
        SB["sync-batch-delta.ps1<br/>(skills-catalog.txt)"]
        SD["sync-deps.{ps1,sh}"]
        VS["Staging Verdaccio +<br/>Docker pip download"]
        SB --> SD
        SD --> VS
    end

    subgraph Transfer["跨网摆渡"]
        OB["Offline Bundle / 批次增量包<br/>镜像 + Skill/套件 + npm + PyPI + SHA256"]
    end

    subgraph Intranet["纯内网环境（无外网）"]
        subgraph Stack["单机 Docker Compose（1xxxx 端口段）"]
            WEB["SkillHub Web (:18088)"]
            SRV["SkillHub Server (:18080)<br/>(Local FS, 2万文件上限)"]
            SCN["Skill Scanner<br/>(YARA + 内网大模型)"]
            DB[("PostgreSQL 16 (:15432)<br/>+ Redis 7 (:16379)")]
            VER["离线 Verdaccio (:14873)<br/>(禁用 uplinks)"]
            PYP["离线 pypiserver (:18081)<br/>(simple-dir, 禁用回退)"]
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
    SB --> OB
    VS --> OB
    OB -- "import-bundle / import-batch-delta" --> Stack
```

---

## 核心特性

| 能力 | 说明 |
|---|---|
| **一键构建全量离线包** | 支持 Windows（PowerShell）与 Linux/macOS（Bash），自动拉取 7 个锁定版本的 `linux/amd64` 镜像（含 `verdaccio:6` 与 `pypiserver:v2.3.2`）、预热 `@astron-team/skillhub` 及跨平台 Python 3.12/3.13 二进制依赖，并输出 `MANIFEST.txt` 与 `SHA256SUMS.txt`。 |
| **周期性批量增量同步（Skill + 套件 + 依赖）** | 平时只需往 `online/skills-catalog.txt` 贴 GitHub 链接；`sync-batch-delta.ps1` 自动按水位线只打包新增/变更 Skill 与套件、自动扫描 `requirements.txt` / `package.json` 提取增量依赖，内网一条 `import-batch-delta.sh` 全自动幂等导入并验收。 |
| **独立 npm / PyPI 增量同步** | 外网维护持久化 Staging 目录；按需提取新 CLI / MCP Server / Python 编译库，打出单个合并增量包（`sync-deps.{ps1,sh}` → `import-deps.sh`），`pypiserver` 采用 `--backend simple-dir` 实时刷新索引。 |
| **本机隔离测试沙箱** | `deploy/scripts/local-test.ps1` 直接加载刚打出的离线 Verdaccio / PyPI 归档启动独立测试栈（不污染 `deploy/.env`），自动执行 Web / API / Scanner / 离线镜像冒烟校验。 |
| **Authentik OIDC 与私有 CA 开箱支持** | 独立的 `deploy/oidc.env.example`（通过可选 `env_file` 注入，避免空值阻塞启动），并内置离线 `build-truststore.sh` 自动生成 JVM `cacerts` 与 Python `ca-bundle.pem`。 |
| **内网大模型安全审查** | 将 `skillhub-scanner`（Cisco AI Skill Scanner + YARA + LLM 审查）直接接入内网 OpenAI 兼容 `/v1/chat/completions` 接口，随仓附带正常测试包与合成恶意金丝雀用于验收。 |
| **跨平台研发一键上手** | 提供 Windows（`setup-client.ps1`，兼容默认 ExecutionPolicy、无 BOM 写入配置）与 macOS/Linux（`setup-client.sh`）脚本，一键配齐 SkillHub CLI、内网 npm 源、内网 pip 源与 `~/.agents/skills`。 |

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
- `docker-images-v0.2.29.tar.gz` — 7 个锁定版本的容器镜像（含 `verdaccio:6` 与 `pypiserver:v2.3.2`）
- `verdaccio-storage-full.tar.gz` — 预热好的离线 npm 仓库数据（含 `@astron-team/skillhub` 及全部传递依赖）
- `pypi-packages-full.tar.gz` — Python 3.12/3.13 的离线 wheel，覆盖 Windows x64 和 Linux x64（glibc 2.28 及以上）
- `skill-marketplace-files.tar.gz` — 部署编排、脚本、文档与冷启动种子 Skill
- `MANIFEST.txt` 与 `SHA256SUMS.txt`

### 2. 导入内网前在本机验证（可选，Windows）

```powershell
# 启动独立测试栈（自动解压离线包里的 Verdaccio 存储）
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action up

# 执行自动化健康检查 + 离线 npm 查询冒烟测试
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action smoke

# 浏览器访问 http://localhost:18088（初始管理员：admin / ChangeMe!2026）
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
  -NpmRegistry "http://192.0.2.10:14873" `
  -PypiIndexUrl "http://192.0.2.10:18081/simple/"
```

**macOS / Linux (Bash)：**
```bash
./client/setup-client.sh \
  --skillhub-url "https://skillhub.internal.example.com" \
  --npm-registry "http://192.0.2.10:14873" \
  --pypi-index-url "http://192.0.2.10:18081/simple/"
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

## 周期性批量增量同步（Skill + 套件 + 依赖一包搞定，推荐）

无需逐个 Skill 手工导出导入，所有待同步的 GitHub Skill 仓库（自动识别单 Skill 或多 Skill 套件）和本地自研目录统一登记在 **`online/skills-catalog.txt`**，隔一段时间外网 1 条命令 + 内网 1 条命令即可闭环：

1. **外网机** — 往 `online/skills-catalog.txt` 追加 GitHub 链接（或用 `-Add` 参数），运行统一批次打包脚本（自动按 commit 水位线跳过无变更项、自动扫描 `requirements.txt` / `package.json` 拉取新增依赖）：
   ```powershell
   # 快速新增一个 GitHub Skill 仓库并立即同步
   powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -Add "https://github.com/owner/my-skill.git"

   # 或按周期（每周/每半月）一键打包清单内全部新增与更新项
   powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1
   ```
   输出唯一传输文件：`dist/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz`（及 `.sha256`）。
   文件名和版本都使用北京时间（UTC+8）。SkillHub 版本采用 `YYYYMMDD.HHMMSS.毫秒` 三段数字，例如 `20261209.91308.42` 表示 2026-12-09 09:13:08.042，时分秒和毫秒的前导零按 SemVer 规则省略。同一批次的单 Skill 和 Suite 共用该版本，上游 commit 记录在包内清单。

2. **内网 Ubuntu 服务器** — 摆渡这 1 个 `.tar.gz` 后执行 1 条幂等导入命令（也可直接把 [`docs/agent-import-batch-delta.md`](./docs/agent-import-batch-delta.md) 交给内网 Agent 自动执行）：
   ```bash
   ./deploy/scripts/import-batch-delta.sh /tmp/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz
   ```
   自动完成 SHA256 校验、导入新增 npm/PyPI 依赖、幂等发布单 Skill（同版本跳过）、已有 Suite 自动从 `CREATE` 适配为 `UPDATE`、以及 Linux + Windows 双平台离线 `pip --dry-run` 校验。

花叔技能使用现有 npm/PyPI 镜像。女娲以 `global/huashu-nuwa` 安装，字幕下载需能访问视频来源。花叔 Motion 的 `huashu-motion` CLI 由 npm 镜像提供，客户端需有 Node.js 22+、Chrome/Chromium/Edge 和 FFmpeg。花叔 Design 的导出脚本可借用已装的 Chrome 或 Edge。花叔 Art Motion 的渲染环境需提前准备与 Python Playwright 匹配的 Chromium 和 FFmpeg。浏览器及 FFmpeg 由客户端环境提供。

---

## 单独增量同步依赖（npm + Python）

如仅需补充 npm 包（CLI、MCP Server）或 Python 库（未涉及新 Skill），可直接使用统一依赖同步命令：

1. **外网机** — 在 `online/npm-packages.txt` 或 `online/pypi-packages.txt` 中追加包名，运行统一提取脚本（PyPI 侧自动通过 Docker 容器跨平台拉取 Windows + Linux × Python 3.12/3.13 二进制 `.whl`，本机无需装 Python），打出**单个合并增量包**：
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
│   ├── sync-batch-delta.ps1       # 周期性一键批次增量打包（Skill + Suite + 依赖）
│   ├── skills-catalog.txt         # 统一 Skill / 套件清单（支持 GitHub 与本地目录）
│   ├── sync-deps.{ps1,sh}         # 统一一键提取 npm + PyPI 合并增量包
│   ├── sync-npm-delta.{ps1,sh}    # Verdaccio npm 增量依赖提取脚本
│   ├── sync-pypi-delta.{ps1,sh}   # 跨平台 Docker Python wheel 提取脚本
│   ├── sync-github-skills.ps1     # 传统仅 Suite 的 GitHub 追踪脚本（兼容保留）
│   ├── npm-packages.txt           # 需提取的 npm 包清单
│   ├── pypi-packages.txt          # 需提取的 Python 库清单
│   ├── github-skills.txt          # 传统 Suite 仓库清单（兼容保留）
│   └── verdaccio-staging.yaml     # 外网 staging Verdaccio 配置
├── deploy/                        # 内网侧 Docker Compose 与运维脚本
│   ├── docker-compose.yml         # SkillHub v0.2.29 + Verdaccio + pypiserver (+ 可选 github-sync)
│   ├── .env.example               # 内网环境变量模板
│   ├── oidc.env.example           # Authentik OIDC 独立环境模板
│   ├── nginx/skillhub-proxy.conf.example  # 内网 HTTPS 反代模板（SkillHub + 双镜像）
│   ├── verdaccio/config.yaml      # 纯离线 Verdaccio 配置（禁用 uplinks）
│   ├── mirror-portal/             # 内网 mirror-portal 镜像站与接入主页（:18089，复用已有 nginx 镜像）
│   ├── certs/README.md            # 内网私有 CA 证书注入指引
│   └── scripts/
│       ├── import-bundle.sh       # 内网全量离线包导入脚本
│       ├── import-batch-delta.sh  # 内网一键批次增量导入（依赖 + 单 Skill + 套件）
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
│   ├── agent-deploy-runbook.md           # 可直接交给内网 Coding Agent 逐步执行的首次部署手册
│   ├── agent-import-batch-delta.md       # 可长期复用的内网 Agent 周期批次增量导入手册
│   ├── agent-deploy-troubleshooting.md   # Agent 按需读取的排障与回滚参考手册
│   ├── developer-quickstart.md           # 一页纸 Windows 10 / Ubuntu 研发速查手册
│   ├── poc-runbook.md                    # 5 条 PoC Go/No-Go 验收手册与排障速查
│   └── adr/                              # 架构决策记录（0001-0003）
├── .github/workflows/ci.yml       # 自动化语法、Compose 与脱敏门禁 CI
├── CHANGELOG.md                   # 版本更新日志
├── VERSION                        # 当前发布版本
└── GLOSSARY.md                    # 领域术语表
```

---

## 文档与决策记录

- **[Agent 自动部署手册](./docs/agent-deploy-runbook.md)** — 可直接交给内网 Ubuntu Coding Agent 逐步执行的首次部署与运维手册。
- **[Agent 批次增量导入手册](./docs/agent-import-batch-delta.md)** — 可长期复用的内网 Agent 周期批次导入手册（`skillhub-batch-delta-*.tar.gz`）。
- **[PoC 验收手册](./docs/poc-runbook.md)** — 完整的 5 条 Go/No-Go 验收线、Authentik OIDC 配置步骤与内网常见排障表。
- **[GLOSSARY.md](./GLOSSARY.md)** — 项目统一领域术语定义。
- **[ADR-0001](./docs/adr/0001-adopt-skillhub-via-offline-poc.md)** — 为何先通过离线 PoC 采用 `iflytek/skillhub` 而非基于 Gitea 自研。
- **[ADR-0002](./docs/adr/0002-offline-verdaccio-sync-for-cli-and-deps.md)** — 为何采用配对离线 Verdaccio 镜像同步 CLI 与 npm 依赖。
- **[ADR-0003](./docs/adr/0003-offline-pypiserver-and-unified-deps-sync.md)** — 为何增加离线 `pypiserver` 跨平台 wheel 采集与统一一键依赖同步。

## 开源协议

基于 [Apache License 2.0](./LICENSE) 开源。
