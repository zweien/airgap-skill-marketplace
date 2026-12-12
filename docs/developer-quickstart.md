# 内网研发一页纸上手手册（Windows 10 / Ubuntu）

本手册面向日常使用与分享 Agent Skill 的研发同事，**3 分钟完成环境初始化并开始使用内网 Skill 市场**。

> 请先向管理员获取以下 3 个内网地址（以及可选的私有 CA 证书文件 `internal-ca.crt`）：
> - SkillHub 地址（例：`https://skillhub.internal.example.com`）
> - 内网 npm 镜像地址（例：`https://npm.internal.example.com` 或 `http://192.0.2.10:14873`）
> - 内网 PyPI 镜像地址（例：`https://pypi.internal.example.com/simple/` 或 `http://192.0.2.10:18081/simple/`）

---

## 第 1 步：一键初始化本机环境（只需执行一次）

前置要求：本机已安装 Node.js（v18+）；如需运行 Python 类 Skill 脚本，本机需有 Python 3.12–3.13。

### Windows 10（PowerShell）
```powershell
powershell -ExecutionPolicy Bypass -File .\client\setup-client.ps1 `
  -SkillHubUrl "https://skillhub.internal.example.com" `
  -NpmRegistry "https://npm.internal.example.com" `
  -PypiIndexUrl "https://pypi.internal.example.com/simple/"
  # 若内网使用私有 CA，追加： -CaCert "C:\certs\internal-ca.crt"
```

### Ubuntu（Bash）
```bash
./client/setup-client.sh \
  --skillhub-url "https://skillhub.internal.example.com" \
  --npm-registry "https://npm.internal.example.com" \
  --pypi-index-url "https://pypi.internal.example.com/simple/"
  # 若内网使用私有 CA，追加： --ca-cert /etc/ssl/certs/internal-ca.crt
```

脚本将当前用户的默认 npm 源和 `@astron-team` 源都设置为指定的 Verdaccio 镜像，再安装 `@astron-team/skillhub` CLI。后续普通 `npm install` 和 `npx` 会使用该镜像。项目 `.npmrc` 或环境变量有优先级更高的配置时，安装脚本会提示检查。脚本还支持配置 pip 离线源，并写入 `~/.skillhub/config.json` 和创建 `~/.agents/skills`。

---

## 第 2 步：登录内网 Skill 市场

- **Windows 10**：使用 `skillhub.cmd`（避免 Win 10 默认 PowerShell 执行策略拦截 `.ps1`）；
- **Ubuntu**：直接使用 `skillhub`。

```bash
# 通过内网 Authentik SSO（Device Flow）浏览器授权登录
skillhub login

# 确认当前登录身份
skillhub whoami
```

---

## 第 3 步：日常高频 6 条命令

所有 Skill 默认安装到通用全局目录 **`~/.agents/skills`**（跨项目复用）；如需仅对当前代码仓生效，把 `--dir` 改为 `./.agents/skills`。

| 场景 | Ubuntu 命令 | Windows 10 (PowerShell) 命令 |
|---|---|---|
| **浏览 / 搜索 Skill** | `skillhub search "code-review"` | `skillhub.cmd search "code-review"` |
| **安装单个 Skill** | `skillhub install global/tdd --dir ~/.agents/skills` | `skillhub.cmd install global/tdd --dir "$HOME\.agents\skills"` |
| **整套安装 Skill Suite** | `skillhub suite install @global/matt-pocock-skills --dir ~/.agents/skills` | `skillhub.cmd suite install @global/matt-pocock-skills --dir "$HOME\.agents\skills"` |
| **检查本地 Skill 更新** | `skillhub outdated --dir ~/.agents/skills` | `skillhub.cmd outdated --dir "$HOME\.agents\skills"` |
| **升级单个 / 整套套件** | `skillhub upgrade global/tdd --dir ~/.agents/skills` / `skillhub suite upgrade @global/matt-pocock-skills` | 同左（替换为 `skillhub.cmd`） |
| **分享发布自己的 Skill** | `skillhub publish ./my-skill --namespace team --changelog "v1.0.0"` | `skillhub.cmd publish .\my-skill --namespace team --changelog "v1.0.0"` |

> 💡 **零依赖兜底**：单个 Skill 也可以直接在浏览器打开详情页点 **Download ZIP**，手动解压到 `~/.agents/skills/<skill-slug>/`。

---

## 第 4 步：安装 Python 类 Skill 依赖（按需）

部分带自动化脚本的套件（例如公文排版套件）需要 Python 第三方库。初始化脚本已经自动帮你配好内网离线 `pip` 源，直接安装即可：

```bash
# 示例 1：安装公文写作套件所需的 Python 依赖（全离线走内网 pypiserver）
pip install python-docx openpyxl lxml matplotlib pymupdf

# 示例 2：安装带 requirements.txt 的 Skill（如 ppt-master）全部配套依赖
pip install -r ~/.agents/skills/ppt-master/requirements.txt
# Windows PowerShell / CMD：
# pip install -r "%USERPROFILE%\.agents\skills\ppt-master\requirements.txt"
```

> 💡 **Ubuntu 24.04 提示**：Ubuntu 24.04 系统自带 Python 3.12 并启用了 PEP 668 保护，直接执行系统 `pip install` 会提示 `externally-managed-environment`。推荐使用虚拟环境安装（或在个人开发机追加 `--break-system-packages`）：
> ```bash
> python3 -m venv ~/.venvs/agent-skills
> source ~/.venvs/agent-skills/bin/activate
> pip install python-docx openpyxl lxml matplotlib pymupdf
> ```

> 遇到 `No matching distribution found`（内网镜像暂未收录该包）时，请把包名与版本号发给管理员，管理员在外网机追加到 `online/npm-packages.txt` 或 `online/pypi-packages.txt` 后跑一次 `sync-deps` 即可增量导入内网。

---

## 常见问题速查

- **Windows 10 报 `running scripts is disabled on this system`**：执行 `skillhub.cmd` / `npm.cmd`，不要直接敲 `skillhub` / `npm`；运行 `.ps1` 脚本时统一加 `powershell -ExecutionPolicy Bypass -File ...`。
- **Windows 10 执行 `skillhub login` / `list` / `whoami` 报 `Error: unexpected failure`**：常见原因是 `~/.skillhub/config.json` 含 UTF-8 BOM（旧版 PowerShell `Set-Content -Encoding UTF8` 写入所致）。重新运行最新版 `client/setup-client.ps1` 或在 PowerShell 中以无 BOM UTF-8 重写该文件即可恢复。
- **安装大型 Skill（如 `ppt-master`）时 `skillhub install` 报 `Error: unexpected failure`**：上游 `@astron-team/skillhub` CLI 硬编码了 `MAX_ZIP_ENTRIES = 500` 解压上限。重新运行最新版 `client/setup-client.ps1` / `setup-client.sh` 即可自动将本机 CLI 上限放宽到 `20000`（或从 Web 页直接下载 ZIP 解压）。
- **Coding Agent 没识别到刚装的 Skill**：确认 `~/.agents/skills/<slug>/SKILL.md` 存在，然后重启或新开一次 Agent 会话。
- **HTTPS 报证书不可信**：重新运行第 1 步脚本并带上私有 CA 证书路径（`-CaCert` / `--ca-cert`），Ubuntu 用户需把 `export NODE_EXTRA_CA_CERTS=...` 写入 `~/.bashrc` 并 `source ~/.bashrc`。
