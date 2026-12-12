# Skill 离线运行组件

npm 包继续由 Verdaccio 提供，Python wheel 由 PyPI 镜像提供。浏览器和系统安装包通过镜像站的「离线安装包」分区发布。管理员更新时只传本次新增的安装包，客户端按功能选装。

## 内网管理员导入

在镜像站现有部署目录中操作。将对应批次的压缩包和各自的 `.sha256` 文件放在同一目录。

1. 若尚未导入上一个 Skill 和依赖批次，先按 [批次导入手册](agent-import-batch-delta.md) 导入，确保内网源已有 Playwright、Huashu Motion 等包。
2. 用原有依赖导入脚本导入 `pypi-packages-runtime-delta-*.tar.gz`。它包含 Windows 和 Linux x64 的 `libclang==18.1.1`，以及 CairoSVG 和相关 wheel。
3. 校验并解压 `skill-runtime-portal-update-*.tar.gz` 到仓库根目录。更新包包含镜像站页面、Nginx 下载路由和运行组件导入脚本。若部署有定制页面，先合并这些文件。站点自定义的 `config.js` 和 `deploy/.env` 由部署管理员管理。
4. 在仓库根目录导入对应的 `skill-runtime-downloads-*.tar.gz`，随后校验并重载镜像站的 Nginx。

```bash
bash deploy/scripts/import-deps.sh /path/to/pypi-packages-runtime-delta-批次号.tar.gz
bash deploy/scripts/import-runtime-downloads.sh /path/to/skill-runtime-downloads-批次号.tar.gz

docker compose -f deploy/docker-compose.yml --env-file deploy/.env exec -T mirror-portal \
  nginx -t -c /etc/nginx/mirror-portal.conf
docker compose -f deploy/docker-compose.yml --env-file deploy/.env exec -T mirror-portal \
  nginx -s reload -c /etc/nginx/mirror-portal.conf
```

验证镜像站的 `/downloads/runtimes/index.json` 可读取，再点开「离线安装包」检查实际文件。站点下载清单提供 `SHA256SUMS.txt` 和上游来源。导入脚本保留此前已发布的浏览器版本。

## 客户端按需安装

| 使用场景 | 安装方式 |
| --- | --- |
| 自动截图、PDF 或 PNG 导出 | 从内网 npm 或 PyPI 安装页面标出的 Playwright 版本，再复制页面里的浏览器下载源设置。页面标为 Headless Shell 时用 `playwright install chromium --only-shell`，适用于默认无头渲染。需要可见窗口或指定浏览器通道的流程需安装完整 Chrome 或 Edge。 |
| Windows 视频导出 | 用 `tar.exe -xf` 或 7-Zip 解压 FFmpeg，加入解压目录下的 `bin` 到用户 Path，重开终端后运行 `ffmpeg -version` 和 `ffprobe -version`。 |
| Windows 公文和 Office 预览 | 安装 LibreOffice 的 x64 MSI。解压 Poppler，将解压目录下的 `Library\bin` 加入用户 Path，用 `pdftoppm -v` 验证。若脚本找不到 LibreOffice，将其安装目录中的 `program` 加入用户 Path。公文指定字体从单位授权的软件分发渠道安装。 |
| Linux 视频导出 | 从页面下载 Linux x64 的 FFmpeg 归档，解压后将同目录下的 `bin` 加入 PATH。也可使用发行版自身的内网 APT 包。 |
| Ubuntu 24.04 x64 浏览器和 Office 底层库 | 从同版本内网 APT 源安装 Chromium 系统库、`libreoffice-writer`、`poppler-utils`、`libcairo2`。也可下载页面列出的 Ubuntu DEB 包，解包后用下方的本地安装命令。 |
| Archify C/C++ | 在 Archify 使用的 Python 环境中执行 `python -m pip install libclang==18.1.1`。该 wheel 已带 Python 绑定和原生库。项目还需预先生成 `compile_commands.json`。同一个 Python 环境使用一种 clang 绑定来源。 |
| Archify Go 和 Rust | Go 使用项目兼容的 Go 版本。Rust 使用项目兼容的 Cargo 和 rustc，并在联网环境按 Archify 自带锁文件准备 helper 所需的 crates，再将 Cargo 缓存转到内网。 |
| 口播和逐字对齐 | 按 Huashu Motion 所用版本单独准备 Kokoro、Whisper 模型与 `whisper-cli`，从单位模型制品库分发。 |

Huashu Motion 和 Fireworks 技术图建议使用共同支持的 Node.js 24 LTS。使用外部 AI 服务、YouTube 素材或远端协作系统的流程还取决于对应服务的内网可达性。

浏览器镜像采用 Playwright 的标准下载目录。本地项目已经安装 npm 版 Playwright 时，可在设好下载源后执行 `node ./node_modules/playwright/cli.js install chromium --only-shell`。用 Python 版时执行 `python -m playwright install chromium --only-shell`。具体参数以镜像站列出的浏览器包为准。

使用 `uv run` 的 Skill 可以在当前终端设置 `UV_DEFAULT_INDEX` 为镜像站给出的内网 PyPI `/simple/` 地址，并设置 `UV_PYTHON_DOWNLOADS=never` 使用已安装的 Python。默认无头浏览器可支持多数截图流程。若 Skill 显式指定 `channel` 或完整浏览器路径，按该 Skill 的要求使用已部署的 Chrome 或 Edge。

用完全离线的 DEB 包时，在 Ubuntu 24.04 x64 上解压到单独目录，然后从该目录执行下列命令。这次安装只使用本地文件。

```bash
sudo apt-get -o Dir::Etc::sourcelist=/dev/null -o Dir::Etc::sourceparts=- \
  --no-install-recommends install ./*.deb
```

已有内网 APT 源、或已安装系统包比离线包更新的机器，可优先从内网 APT 安装缺少的组件。检查 Chromium 的系统依赖可运行 `python -m playwright install-deps --dry-run chromium`。后续补包时，在同版本、同架构的干净联网环境，用 APT 的 `--download-only` 下载所需包及传递依赖，再将 APT 缓存的 DEB 一起转入。

Windows 如使用 CairoSVG 后端，另需相同架构的 Cairo 库，也可选择 Skill 已支持的浏览器或 Pillow 渲染后端。
