# uv 用户配置增量补丁

适用于已经安装 idrl-uv-0.12.24.zip 或 idrl-python-3.10-3.14.zip 的镜像站。仅更新门户的接入指南和 client/setup-uv.py，沿用现有 wheel、解释器和站点配置。无需外网或重启服务。

## 管理员

服务器需有 Python 3.8+、Docker Compose v2，mirror-portal 和 pypiserver 正在运行。沿用现有 SkillHub Web 和 pypiserver v2.3.2 镜像。将 ZIP 和校验文件放到 /tmp，通过可信渠道核对摘要。在部署根目录执行以下命令。若原部署指定了 COMPOSE_PROJECT_NAME，请沿用原值。

```bash
(cd /tmp && sha256sum -c idrl-uv-user-config.zip.sha256) &&
python3 /tmp/idrl-uv-user-config.zip apply
```

无需解压。将 apply 换成 verify 可校验包内文件，换成 check 或省略动作只做预检。备份位于 backups/mirror-portal/。使用同一个 ZIP 执行 rollback 可撤回最近一次升级，若升级后文件又有改动会停止。服务器回滚不会撤销开发机的用户配置。

## 开发机

1. 刷新镜像站「接入指南 → 安装 uv」（站点根地址后加 ?tool=uv#manual）。每台开发机的每个用户重新下载 setup-uv.py，在下载目录按页面命令运行一次。即使已安装 uv 也需执行。需要 Windows x64 或 Ubuntu x64、Python 3.8+。没有 Python 时可从本站「离线安装包」下载、校验并解压，使用解压出的解释器运行脚本。
2. 完全退出终端和 IDE，再打开运行 `uv --version` 和 `uvx --version`。确认版本为 0.12.24。Windows 若仍未刷新 PATH，可注销再登录。Ubuntu 脚本配置 Bash。其他 shell 需自行将 ~/.local/share/idrl/uv/0.12.24 加入 PATH。
3. 已部署解释器包时，在空目录试用以下命令。仅部署 uv 的站点使用本机现有 Python，将第一行改为 `uv init`。日后镜像站新增解释器后，再按更新后的页面命令执行一次脚本即可。

```bash
uv init --python 3.12.15
uv add openpyxl==3.1.5
uv run python -c "import openpyxl; print(openpyxl.__version__)"
```

项目版本由 .python-version 保存。需要切换时在项目根目录执行 `uv python pin 3.12.15`，然后用 `uv run python --version` 核对。切换前检查 requires-python 和项目依赖，uv 可能重建 .venv。

## 配置说明

- 脚本为当前用户设置 PATH，写入 Windows 的 %APPDATA%\uv\uv.toml 或 Linux 的 ~/.config/uv/uv.toml（已设 XDG_CONFIG_HOME 时使用该目录）。镜像站有解释器清单时会保存 --python-mirror，否则禁用自动下载。访问内网服务不要加 --offline。
- 保留无关配置和已有工具。已有手工配置的源冲突时请检查提示并自行合并。修改已有文件前会在同目录保留 .idrl-*.bak 备份。仅安装工具可追加 --install-only。--ca-cert 仅用于安装脚本下载 wheel，uv 使用时也需要信任内网证书。
- 已有 UV_* 环境变量、项目配置可能覆盖用户设置。旧 uv.lock、直接链接或 Git 依赖也可能指向其他源，执行 uv sync 前先核对地址。
