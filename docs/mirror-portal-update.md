# 内网研发镜像站离线升级

## 已上线站点

适用于仓库标准 Docker Compose 部署。内网主机需要 Python 3.8+、支持 `up --wait` 的 Docker Compose v2 或更高版本，以及原有的 SkillHub Web 和 pypiserver 镜像。升级会短暂重建门户、目录和更新容器，原有镜像服务、SkillHub 和数据库继续运行。运行时不需要联网。

在外网工作区根目录运行 `python online/portal-update.py`。将生成的 ZIP 解压，保留整个 `online/` 目录供外网打包。将 `.pyz`、`.pyz.sha256` 和本文拷入内网的独立批次目录。首次部署仍使用原来的全量离线包。

以下示例将本批次两个文件放在 `/tmp/idrl-update/`。在**已部署的仓库根目录**执行，当前目录应包含 `deploy/.env`。如果平时指定 `docker compose -p`，先设置同名的 `COMPOSE_PROJECT_NAME`。

```bash
(cd /tmp/idrl-update && sha256sum -c idrl-portal-*.pyz.sha256) &&
python3 /tmp/idrl-update/idrl-portal-*.pyz apply
```

- 想先检查时，把 `apply` 换成 `check`。检查会核对文件、Compose 配置和运行中的门户，列出将要替换的文件。校验值用于检查传输是否完整，升级包应来自可信构建环境。
- 脚本在 `backups/mirror-portal/` 备份变更文件，向 Compose 添加或更新目录服务，使用本地镜像启动并检查 Nginx 和目录。重复执行相同版本且文件未变时不会重启。
- 已有 `config.js`、`.env`、证书、依赖包、DSH 清单和离线下载区保留。自行修改过门户 HTML、Nginx 配置或 `import-deps.sh` 的站点应先检查差异。自定义存储目录、Compose 覆盖文件或网络的站点应先适配目录服务的只读挂载和服务名。
- 若本地目录健康检查失败，脚本尝试恢复旧版。SkillHub 访问异常单独告警，门户仍提供可用的软件包。手动恢复最近一次升级时，在相同目录使用同一批次的升级包执行下列命令。

```bash
python3 /tmp/idrl-update/idrl-portal-*.pyz rollback
```

若升级后又修改了受管理文件，回滚会提示冲突文件。先保留本地差异并对照备份处理。回滚门户不撤销后来导入的依赖或已发布的 Skill。

## 从页面申请和导入依赖

首次启动后，更新服务在部署根目录的 `.portal-state/admin.key` 生成管理密钥。本机测试栈使用 `.local-test/portal-state/admin.key`。仅部署管理员读取该文件。管理页面使用 HTTPS 或本机回环地址。未部署 HTTPS 时，可用 SSH 本地转发访问服务器的 18089 端口。若使用反向代理，请允许 `/updates/` 的 POST、Authorization 请求头和大文件上传，并设置足够的超时时间。参考仓库中的 `deploy/nginx/skillhub-proxy.conf.example`。

1. **内网研发人员**打开「依赖申请」，或在无搜索结果时点「申请补充依赖」。选择 npm 或 Python，填写包名。版本号留空采集最新可用版本，也可填精确版本。相同申请会合并计数。
2. **内网管理员**在「更新管理」输入密钥，核对包名、版本、来源和用途，勾选申请并点「导出清单」。每批最多 100 项，同包不同版本分批导出。只有批次编号、格式标识、类型、包名和版本写入 JSON。导出后可以重新下载，撤回会使旧清单失效。
3. **外网管理员**在装有 Docker Desktop（Linux 容器）、Node.js、npm 和 tar 的 Windows 电脑上，双击 `online/build-requests.cmd`，选择 JSON 清单。采集在临时目录完成，目标为 Windows / Linux x64，Python 3.12 和 3.13 的二进制 wheel。打包工具把 `idrl-deps-*.tar.gz` 和配套的 `.sha256` 放在 JSON 所在目录的 `dist/` 下。把这两个文件一起带回内网。也可运行以下命令。

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\online\build-requests.ps1 -RequestFile .\requests.json
   ```

4. **内网管理员**在「更新管理」选择两个文件，点「检查增量包」。确认批次、文件数量和包名版本后点「确认导入」。只使用可信渠道返回的文件，SHA-256 检查传输完整性。单包最大 2 GiB，超过时撤回并拆分申请。每次只暂存一个待确认包。不要同时执行命令行导入。
5. **验收**时查看「更新记录」中的批次和结果。下一轮扫描完成后刷新资源目录，核对版本。若没有对应平台的 wheel，或依赖需要浏览器等额外系统组件，需另行准备。

更新服务 `mirror-updates` 复用 pypiserver 镜像，读写 npm、Python 镜像目录和独立状态目录，无需 Docker 套接字。目录查询服务保持只读。管理密钥独立于 SkillHub，浏览器退出管理或刷新即清除。备份时停止更新服务，保护好整个 `.portal-state/`，不要将它带到外网。轮换密钥可在暂停服务后将 `admin.key` 移到受保护的备份位置，再启动服务自动生成新密钥。门户回滚保留状态目录和已入库依赖。

## 其他日常导入方式

原有通用增量包继续使用脚本导入。网页只接收本站导出清单生成的申请增量包。通用脚本导入不进入网页的申请历史。

| 变更 | 操作 | 何时可查 |
| --- | --- | --- |
| npm / Python 依赖 | 继续使用 `bash deploy/scripts/import-deps.sh <依赖增量包>`，或原有批次导入流程 | 完成下一轮扫描后点「刷新」 |
| DSH 插件 | 用新版 `online/sync-deps.ps1` 生成含 npm 的增量包，插件清单随包传递。Shell 版携带仓库当前清单，发布新版本前需先更新清单 | 同时具备清单条目和对应 npm 安装文件后可查 |
| Skill / 套件 | 继续用 SkillHub 发布或审批 | 刷新时重新查询公开版本，草稿和受限条目不公开 |
| 浏览器和运行环境 | 按[运行组件更新说明](./skill-offline-runtimes.md)导入 | 单独从「离线安装包」查看 |
| 首页常用资源 | 修改 `deploy/mirror-portal/config.js`，然后刷新 | 仅显示当前能查到的条目 |

目录服务只读扫描内网文件，每轮结束后间隔 30 秒再次扫描。首次启动或大量导入时需额外等待扫描完成。无需重新生成门户升级包。更新站点界面时才需要打包门户。

旧站点可选在 `window.PORTAL_CONFIG` 内加入以下配置。类型可用 `npm`、`python`、`skill`、`suite`、`dsh`，Skill 和套件需写明命名空间。

```js
featured: ["skill:global/ppt-master", "python:openpyxl", "npm:@astron-team/skillhub"],
```

## 验证

打开原门户地址，搜索一个已知资源，核对内网版本与安装命令。默认端口下可直接检查以下接口。

```bash
curl -fsS http://127.0.0.1:18089/catalog/health
docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs --tail 30 mirror-catalog
```

若出现「暂时无法查询」，先确认相应容器正在运行、服务名能解析。如有 SkillHub 自定义认证策略，检查匿名访问 `/api/web/skills` 和 `/api/web/resources?resourceType=SUITE` 的权限。门户不会使用管理员凭据回退。
