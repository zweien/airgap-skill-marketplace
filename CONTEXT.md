# 内网研发镜像站

研发人员通过镜像站查找内网已有的开发资源，获取安装和接入说明。Skill、Skill 市场和制品镜像沿用[项目术语表](./GLOSSARY.md)中的定义。

## Language

**依赖申请（Dependency Request）**:
研发人员希望镜像站补充某个 npm 包或 Python 包的需求，可指定准确版本。尚未办结的同类型、同包名和同版本申请归为一项。
_Avoid_: 将申请次数当作软件包数量

**申请批次（Request Batch）**:
管理员一次选定并导出的一组依赖申请。撤回后申请回到待处理列表，原批次失效。
_Avoid_: 用普通依赖增量包代指申请批次

**镜像站（Mirror Portal）**:
面向研发人员的内网资源入口，涵盖软件包镜像、Skill 市场、插件和离线安装包。
_Avoid_: 用「Skill 市场」指整个镜像站

**资源目录（Resource Catalog）**:
镜像站中可统一检索的 npm 包、Python 包、Skill 和 DSH 插件的集合。浏览器、FFmpeg 等离线安装包属于独立下载区。
_Avoid_: 用「镜像源列表」指资源目录

**资源类型（Resource Type）**:
研发人员选择安装方式时所区分的类别。即使名称相同，npm 包和 Python 包也是两种不同的资源。
_Avoid_: 将资源类型与镜像服务名称混用

**公开资源（Public Resource）**:
内网研发人员无需登录即可查看的已发布资源。对 Skill 和套件而言，公开范围由 Skill 市场的可见性与发布状态共同决定。
_Avoid_: 将「已导入」或「位于全局空间」等同于「已公开」

**常用资源（Featured Resources）**:
管理员为研发人员精选的公开资源。入选代表管理员推荐，与访问量或下载次数无关。
_Avoid_: 热搜榜、下载排行

**下载排行（Download Ranking）**:
全员可查看的公开资源分类榜单，按各类资源的累计下载次数或套件累计安装次数降序排列。排名不改变「常用资源」的入选结果。
_Avoid_: 管理员精选、工具质量评分

**累计下载次数（Cumulative Downloads）**:
资源在统计范围内的下载次数总和。同一来源重复下载会重复计数，软件包作为间接依赖被下载也计入。
_Avoid_: 下载人数、设备数、实际使用次数

**Python 包（PyPI 包）**:
内网 PyPI 镜像收录的 Python 分发包。pip 是安装这类包的工具。
_Avoid_: PIP 包、pip 仓库

**Skill 套件（Skill Suite）**:
可按一个套件名称整体安装的一组 Skill。套件和其中的单个 Skill 各有自己的名称。
_Avoid_: 将整个套件称为一个 Skill

**DSH 插件**:
供 DeepSeek Harness 使用的扩展。插件由 npm 包分发，插件名称和 npm 包名可以不同。
_Avoid_: 将 DSH 插件称为 Skill
