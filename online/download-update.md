# 下载排行增量升级

适用于已部署 idrl-upgrade-20261227-160426 或 163423 的标准镜像站，兼容原页链接、uv 和 Python 解释器补丁。需要主机 Python 3.8+、Docker Compose v2（支持 --wait）及已有的 SkillHub Web v0.2.29、Verdaccio 6、pypiserver v2.3.2 镜像。无需联网或更新客户端。

## 管理员操作

在维护窗口执行。升级与回滚会短暂中断 npm、Python 下载和目录查询。请先等当前导入、下载任务完成。将 ZIP 和校验文件放入服务器 /tmp，先通过可信渠道核对文件摘要。进入有 deploy/.env 的部署根目录，若部署时指定了 COMPOSE_PROJECT_NAME，先沿用该值。

```bash
(cd /tmp && sha256sum -c idrl-download-ranking.zip.sha256) &&
python3 /tmp/idrl-download-ranking.zip verify &&
python3 /tmp/idrl-download-ranking.zip check &&
python3 /tmp/idrl-download-ranking.zip apply
```

无参数只做 check。脚本保留原站点端口、证书、配置、申请记录与镜像库存。更新受管目录文件和 Compose 中的端口映射，复用已有镜像增加 mirror-downloads 代理。若端口映射或受管文件已手动修改，先核对预检结果。仅支持标准单份 Compose 配置。升级后刷新首页，在榜单切换分类，实际下载一个已入库的包，再过数秒刷新查看变化。

## 统计口径

- 首页按五类资源分别展示前 10 名，点击「完整榜单」分页查看全部有记录的资源。同次数按名称排序。搜索列表、详情页也展示累计次数，选择版本可查看有数据的版本下载量。0 表示已统计但尚无记录，「暂无统计」表示数字不可用。
- npm 和 Python 从启用代理时累计。记录通过原站点端口完整发送的 HTTP 200 包文件，包含间接依赖和重复下载。排除索引、HEAD、失败、中途断开和 206 分段响应。命中客户端缓存、绕过代理直连容器的流量无法计入。数字不代表人数或成功安装量。
- DSH 复用关联 npm 包的下载总量。Skill 下载量和套件安装量分别采用 SkillHub 已有的累计数字。只展示当前公开的条目，不跨类别求和。管理员精选独立维护。
- 统计组件在 Compose 的 download_stats 卷中保存按包和版本汇总的 SQLite 数据。临时队列仅含包文件路径、端口和字节数，通常几分钟内清理。统计库不保存来源、账号、IP 或查询参数。原有服务日志策略不变。请监控 Docker 卷剩余空间，备份时一并保留该卷，避免执行 down -v。

## 可选的构建机排除规则

在 deploy/catalog/exclude-build.geo 里每行写一个要跳过的来源地址或网段，格式如 `192.0.2.42 1;`。文件放在门户网页目录之外。若前方有受信任的反向代理，在 deploy/catalog/trusted-proxy.inc 中仅信任已核实的代理地址，例如以下两行。代理必须覆盖客户端传入的 X-Real-IP。直接使用原端口时无需创建此文件。

```nginx
set_real_ip_from 192.0.2.10;
real_ip_header X-Real-IP;
```

替换示例地址后，用下列命令检查并加载配置。规则只影响此后经代理采集的下载。共享出口地址可能连带排除其他机器。SkillHub 原生数字不受影响。

```bash
docker compose -f deploy/docker-compose.yml --env-file deploy/.env exec -T mirror-downloads nginx -t -c /etc/idrl/downloads.conf &&
docker compose -f deploy/docker-compose.yml --env-file deploy/.env exec -T mirror-downloads nginx -s reload -c /etc/idrl/downloads.conf
```

## 回滚

在部署根目录执行 `python3 /tmp/idrl-download-ranking.zip rollback`。只允许撤销最近一次升级，受管文件发生后续修改时停止。备份保存在 backups/mirror-portal/。回滚恢复原端口映射和门户文件，保留镜像包、申请记录、排除规则和计数卷。使用原项目名再次启用后继续累计，回滚期间的下载不补记。
