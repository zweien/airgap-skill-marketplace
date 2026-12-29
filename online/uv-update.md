# 内网 uv 和 uvx 0.12.24 增量更新

适用于已安装 idrl-upgrade-20261227-160426 或 163423 的标准镜像站，兼容两者之间的详情页补丁。需要主机 Python 3.8+、Docker Compose v2、原有运行中的 mirror-portal 和 pypiserver，使用部署自带的 SkillHub Web 和 pypiserver v2.3.2 镜像。更新过程中不联网，不重启服务。

## 管理员

把 ZIP 和校验文件放进服务器 /tmp。先将摘要与可信交付渠道提供的值核对，再从部署根目录执行。若部署时指定了项目名，请设置同名 COMPOSE_PROJECT_NAME。

```bash
(cd /tmp && sha256sum -c idrl-uv-0.12.24.zip.sha256) &&
python3 /tmp/idrl-uv-0.12.24.zip apply
```

单独运行 verify 可以离线检查包内文件。省略命令或使用 check 只预检。使用 rollback 恢复本次修改的门户文件，移除本批新增的脚本与 Linux wheel，保留原有文件和已在开发机安装的工具。若有更新后的本地修改会停止。备份存放于 backups/mirror-portal/。

此包复用原 Windows x64 wheel，增加 Linux x64 wheel、client/setup-uv.py 和接入说明，不改配置、申请记录或现有依赖。目录刷新需要约 30 秒。以后单独重新构建门户或完整库存时，须保留这两个匹配版本的 wheel。

## 开发机

打开镜像站「接入指南 → 安装 uv」，也可在站点根地址后加 ?tool=uv#manual 。下载 setup-uv.py，按系统复制安装和启用命令。开发机需要已有 Python 3.8+，推荐 Python 3.12。支持 Windows x64 和 Ubuntu x64。没有 pip 也可以安装。Windows 若没有 python 命令，可换成 py -3 或现有解释器的完整路径。

脚本只使用内网源中同站点的 wheel。若站点使用私有证书，可通过 --ca-cert 指定受信任的 PEM 文件。也可预先从内网文件列表下载对应的 uv 0.12.24 wheel，运行 python setup-uv.py --wheel 文件名。校验后安装到当前用户主目录的 .local/share/idrl/uv/0.12.24，保留系统已有的 uv。单独使用 --wheel 仅安装工具。

旧版门户显示临时环境变量时，可应用 [uv 用户配置补丁](uv-user-config.md)。新版脚本通过 --index-url 保存用户配置并设置 PATH，关闭并重新打开终端后即可使用。仅安装工具可加 --install-only。项目自己的额外源、直接 URL、Git 依赖及旧的 uv.lock 仍可能指向外网，请逐项核查。使用内网镜像时不加 --offline。若使用 uvx 运行工具，对应 Python 包及目标平台依赖也必须已入库。
