# Python 3.10 至 3.14 内网增量包

适用于已部署 idrl-upgrade-20261227-160426 或 163423 的标准镜像站，兼容两版之间的原页链接补丁及 idrl-uv-0.12.24.zip。此次已附 uv 引导，未安装旧 uv 补丁的站点可直接应用。需要 Python 3.8+、Docker Compose v2、运行中的 mirror-portal 和 pypiserver，复用原 SkillHub Web 与 pypiserver v2.3.2 镜像。建议预留 600 MB 磁盘空间和 1 GB 可用内存。

## 部署

把 ZIP 与校验文件放入 /tmp。先通过可信渠道核对外部摘要。若日常指定了 Compose 项目名，先设置对应的 COMPOSE_PROJECT_NAME。以下命令在已有部署根目录执行。

```bash
(cd /tmp && sha256sum -c idrl-python-3.10-3.14.zip.sha256) &&
python3 /tmp/idrl-python-3.10-3.14.zip apply
```

- 无需解压，运行期间无需外网，不重启服务。可将 apply 改为 verify 在任意目录检查包内文件，改为 check 预览变更，省略动作默认为 check。
- 只更新门户展示、uv 引导和解释器文件。有相同内容的文件会跳过。站点的配置、密钥、业务数据、Skill 与其他镜像包保持原样。备份在 backups/mirror-portal/。用同一 ZIP 执行 rollback 可恢复原文件，移除本次新增文件。若本次变更的文件之后又被修改，回滚会停止。开发机已安装的工具和环境保持原样。
- 若使用反向代理，请确保 /downloads/runtimes/python/ 可下载，并保留 URL 中编码的加号。验收时在镜像站“离线安装包”页面选择平台和版本，尝试下载并运行解释器。

## 开发机

支持 Windows x64 和 Ubuntu x64（glibc）。在门户“离线安装包”中选择 CPython 版本。3.12.15 与档案项目匹配。解释器可共存。3.10、3.11、3.14 的第三方二进制依赖未全量覆盖，需要时在门户申请对应平台的包。

- 若旧版门户显示临时环境变量，先应用 [uv 用户配置补丁](uv-user-config.md)。在“接入指南 → 安装 uv”重新下载脚本并按页面命令运行一次，重开终端即可使用内网源。已有 uv 0.12.24 的开发机也需运行一次。其他版本的 uv 可能要求不同的文件路径。
- 未安装 Python 时，先在“离线安装包”下载对应的 tar.gz 并展开“手动解压与 SHA-256 校验”。在下载目录运行示例。解压后的 Windows 解释器为 python/python.exe，Ubuntu 为 python/bin/python3，可替代系统 python 命令运行 setup-uv.py。Linux 解压须保留软链接和执行权限。
- 在项目根目录通过 uv python pin 保存版本到 .python-version，用 uv run python --version 核对。uv 可能重建项目的 .venv。直接输入 python 仍可能调用系统解释器。项目的 requires-python 和锁文件仍需与目标版本兼容。

## 来源与维护

10 个原始安装包使用 [Astral python-build-standalone 20261003](https://github.com/astral-sh/python-build-standalone/releases/tag/20261003) 的 install_only_stripped 构建，与 uv 0.12.24 内置清单一致。保留原归档及其许可证。每个文件的长度和 SHA-256 见 deploy/mirror-portal/runtime-downloads/python/index.json。可在 [uv 官方 Python 版本说明](https://docs.astral.sh/uv/concepts/python-versions/) 中查看解释器发现方式。
