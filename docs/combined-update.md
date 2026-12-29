# IDRL 研发镜像站统一离线升级

适用于已运行门户、Verdaccio、pypiserver 的标准 Linux Docker Compose 站点。主机需 Python 3.8+、支持 up --wait 的 Compose v2 和原部署的本地容器镜像。使用有权管理 Docker 和写入部署目录的账号。此包不含容器镜像、业务数据库、已发布的 Skill 内容、真实档案或 Python 解释器。Skill 与套件沿用内网 SkillHub。

## 升级

将 ZIP 原样转入内网，无需解压。将文件名替换为实际批次。在部署根目录（含 deploy/.env）运行。若日常用 docker compose -p，请先导出同名 COMPOSE_PROJECT_NAME。自定义存储路径、额外 Compose 覆盖文件或手改门户的站点请先核对差异。建议部署目录额外预留 2 GB。更新时暂停其他导入和发布操作。

```bash
python3 /tmp/idrl-upgrade-批次号.zip apply
```

- 如有外部 .sha256，请先在 ZIP 所在目录执行 sha256sum -c 文件名.zip.sha256。只使用可信来源的升级包。
- 把 apply 改为 verify 可在任意目录验证内置清单。改为 check 可在部署目录预览差异。check 不写部署文件。
- 新增依赖时会短暂停止 Verdaccio 和已运行的更新服务。已有依赖保持原样，不覆盖同名不同内容文件。合并 npm 版本、DSH 目录并保留本地有效的 latest。已有 npm 密钥、.env、门户 config.js、证书、SkillHub 数据和 .portal-state 保留。备份存放于 backups/，仅限管理员读取。
- 依赖写入阶段失败时尝试撤销本阶段的写入。门户升级失败时尝试恢复旧门户，已完成导入的依赖继续保留。修复后可重复 apply。将 apply 改为 rollback 可恢复本批次最近一次门户升级，保留依赖、DSH 增补和申请记录。
- 验收时等待一次目录扫描，搜索 openpyxl、onnxruntime-directml、@astron-team/skillhub 和 DSH 插件。打开 Python 详情可切换 pip / uv 并复制命令。SkillHub 暂时不可用时门户将单独告警。若通过反向代理访问，请参照 proxy.example 核对上传限制和超时设置，已有代理配置不会被替换。

## 附带工具

门户条目可在新标签页打开原服务的说明或文件列表。统一升级会补充 npm 元数据中缺失的 README，保留内网已有的说明。原页地址沿用 deploy/mirror-portal/config.js 的 skillhubUrl、npmRegistryUrl 和 pypiIndexUrl。反向代理需允许访问 SkillHub 网页和 Verdaccio 的 /-/web/detail/ 页面。

- inventory.json 记录软件包清单。npm/、python/ 是本次库存，仅含可用安装文件和配套元数据。
- 后续申请流程见 portal.md 的「从页面申请和导入依赖」。管理密钥位于服务器 .portal-state/admin.key，远程管理使用 HTTPS 或 SSH 本地转发。外网 Windows 电脑解压 online/ 后双击 build-requests.cmd 采集后续申请。
- 档案项目使用 projects/archive-win312.txt。按 projects/archive-win312.md 的 Windows 开发机部分配置。使用本统一包时无需另行导入项目压缩包；无镜像连接时将 ZIP 里的 python/ 目录解压并命名为 wheels，跳过创建目录和解开 tar.gz 的步骤。项目源码、.tools/python、app/models 由项目本身提供。
