# 内网镜像站详情页增量更新

适用于已安装 idrl-upgrade-20261227-160426.zip 的标准部署。本补丁增加原站详情页链接、DSH 卡片定位和 Python 项目说明，补齐 Verdaccio 中缺少的 npm README。仅替换 7 个门户和服务文件，按需补说明。不含依赖安装包、运行环境、数据库和站点配置。

在服务器上将 ZIP 放入 /tmp，无需解压。在原部署根目录运行下列命令。使用与上次相同的账号和 COMPOSE_PROJECT_NAME。请在维护窗口暂停其他导入。

```bash
python3 /tmp/idrl-delta-160426-to-163423.zip apply
```

- 如携带外部校验文件，可先在 /tmp 中运行 sha256sum -c idrl-delta-160426-to-163423.zip.sha256。
- 把 apply 换成 check 可预览变更，verify 可单独检查包内校验值。门户文件与基线不符会停止，已经是目标版本的文件会跳过。
- 仅对已安装且缺少有效说明的 npm 包补充文档。补丁会短暂停止目录、更新服务和需要补文档的 Verdaccio，启动后检查健康状态。不会重启 SkillHub、数据库或 PyPI。
- 原文件保存在 backups/mirror-portal/。用同一 ZIP 将 apply 换成 rollback 可回退本次更新。若更新后相关文件又被修改，回退会停止以保护新数据。
- 刷新门户，打开任意详情检查右上角链接。Python 文件列表沿用内网 PyPI，说明来自对应版本的 wheel。原包未附说明时，仅显示原站可提供的内容。
