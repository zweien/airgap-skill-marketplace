# 内网 Skill Marketplace 离线 PoC 验收手册

本手册对应 [ADR-0001](./adr/0001-adopt-skillhub-via-offline-poc.md) 与 [ADR-0002](./adr/0002-offline-verdaccio-sync-for-cli-and-deps.md)，用于以最小成本验证 `iflytek/skillhub` + 离线 `Verdaccio` 在纯断网内网环境中的可行性。

> **Go / No-Go 决策门槛**：下面 **5 条验收项全部通过** 即进入正式推广；若出现任意硬阻塞且 **2 个工作日内**无低成本绕过方案，则果断切回基于 Gitea 的轻量自研路线。

---

## 阶段 0：外网制作离线包（外网跳板机）

在有互联网和 Docker、Node.js 的机器上执行：

```bash
# 默认锁定 SKILLHUB_VERSION=v0.2.29，架构 linux/amd64
./online/export-bundle.sh
```

执行完成后，将 `dist/skillhub-offline-bundle-v0.2.29/` 整个目录通过安全摆渡导入内网服务器。

---

## 阶段 1：内网导入与启动（内网服务器）

### 1.1 解压仓库文件并导入离线包

```bash
mkdir -p /opt/airgap-skill-marketplace
tar -xzf /path/to/skillhub-offline-bundle-v0.2.29/skill-marketplace-files.tar.gz -C /opt/airgap-skill-marketplace
cd /opt/airgap-skill-marketplace

# 校验 SHA256、加载 Docker 镜像、导入初始 Verdaccio 存储、初始化 deploy/.env
./deploy/scripts/import-bundle.sh /path/to/skillhub-offline-bundle-v0.2.29
```

### 1.2 编辑内网配置

1. 编辑 `deploy/.env`：
   - `SKILLHUB_PUBLIC_BASE_URL`：填写内网访问地址（例如 `https://skillhub.internal.example.com`；纯 HTTP 冒烟时可暂填 `http://<内网IP>:18088` 并将 `SKILLHUB_TRUST_FORWARDED_PROTO=false`、`SESSION_COOKIE_SECURE=false`）。
   - `POSTGRES_PASSWORD`：替换为强密码。
   - `SKILL_SCANNER_LLM_BASE_URL` / `SKILL_SCANNER_LLM_API_KEY` / `SKILL_SCANNER_LLM_MODEL`：填写内网 OpenAI 兼容大模型接口信息。
2. （可选）若内网使用私有 CA 证书：
   - 将根证书放到 `deploy/certs/internal-ca.crt`；
   - 运行 `./deploy/scripts/build-truststore.sh`；
   - 取消注释 `deploy/.env` 中的 `SKILLHUB_JAVA_TOOL_OPTIONS` 与 `SCANNER_SSL_CERT_FILE`。
3. 配置 Authentik OIDC：
   - 在 Authentik 管理后台创建 **OAuth2/OpenID Provider**（Client type: `Confidential`，Scopes: `openid, profile, email`）和对应 **Application**（假设 slug 为 `skillhub`）；
   - 将 Redirect URI 设为：`<SKILLHUB_PUBLIC_BASE_URL>/login/oauth2/code/authentik`；
   - 复制 `deploy/oidc.env.example` 为 `deploy/oidc.env`，填入 `CLIENT_ID`、`CLIENT_SECRET` 和 `ISSUER_URI`（注意 Authentik 的 Issuer URI 末尾带 `/`：`https://<authentik-host>/application/o/skillhub/`）。

### 1.3 启动全栈服务

```bash
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d
docker compose -f deploy/docker-compose.yml --env-file deploy/.env ps
```

确认所有核心容器（`postgres`、`redis`、`skill-scanner`、`server`、`web`、`verdaccio`、`pypiserver`）状态均为 `healthy`，`storage-permissions` 为 `Exited (0)`。

---

## 阶段 2：PoC Go / No-Go 5 条硬验收清单

### 验收项 1：纯断网启动与前端无外网依赖卡死

- [ ] 在完全断网的内网浏览器打开 `<SKILLHUB_PUBLIC_BASE_URL>`，打开 DevTools → Network 面板刷新页面。
- [ ] **通过标准**：页面在 3 秒内正常渲染，无发往公网（Google Fonts / CDN / 外网统计）的挂起或超时请求；`curl -fsS http://127.0.0.1:14873/-/ping` 返回 `{}` 且 `curl -fsS http://127.0.0.1:18081/health` 返回 HTTP 200。

### 验收项 2：Authentik OIDC 单点登录与 Token 签发

- [ ] 在登录页点击 **Authentik SSO**，完成跳转登录并返回 SkillHub 首页。
- [ ] 使用管理员账号（初始可使用 `deploy/.env` 中的 `BOOTSTRAP_ADMIN_USERNAME`）在后台创建一个公共 **Team Namespace**（例如 `team`），将当前 Authentik 测试账号加入为成员。
- [ ] 在个人设置中确认可以正常创建/查看 Scoped API Token（或后续直接用 `skillhub login` Device Flow 授权）。
- [ ] **通过标准**：Authentik 登录回跳无 SSL/回调报错，能稳定识别用户身份。

### 验收项 3：内网大模型 Security Scan 区分正常与恶意 Skill

- [ ] 在开发机或内网运维机安装 CLI 并登录后，分别发布两个 PoC 测试包：
  ```bash
  # 1) 正常测试 Skill（预期通过 Security Scan）
  skillhub publish ./skills/poc-test/poc-benign-hello --namespace team

  # 2) 模拟恶意测试 Skill（预期触发高危拦截/告警，切勿放行或安装！）
  skillhub publish ./skills/poc-test/poc-malicious-canary --namespace team
  ```
- [ ] 检查 `docker compose -f deploy/docker-compose.yml --env-file deploy/.env logs -f skill-scanner` 与 Web 端审核/扫描报告页面。
- [ ] **通过标准**：
  - `skill-scanner` 成功调用内网大模型（无连接/证书/鉴权错误）；
  - `poc-benign-hello` 扫描通过并可正常上架；
  - `poc-malicious-canary` 被识别出 Prompt 注入 / 密钥泄露 / 危险外联风险并阻断自动上架。
  - 验证完毕后删除/驳回 `poc-malicious-canary`。

### 验收项 4：无外网客户端 CLI 闭环 + Coding Agent 触发

- [ ] 在一台纯内网研发电脑（Windows 执行 `client/setup-client.ps1`，macOS/Linux 执行 `client/setup-client.sh`）完成初始化：
  ```powershell
  # Windows 示例
  powershell -ExecutionPolicy Bypass -File .\client\setup-client.ps1 `
    -SkillHubUrl "https://skillhub.internal.example.com" `
    -NpmRegistry "http://<内网服务器IP>:14873" `
    -PypiIndexUrl "http://<内网服务器IP>:18081/simple/"
  ```
- [ ] 在研发电脑终端执行完整闭环：
  ```bash
  skillhub login
  skillhub whoami
  skillhub search "poc-benign"
  skillhub install team/poc-benign-hello --dir ~/.agents/skills
  skillhub list --dir ~/.agents/skills
  ```
  *(Windows PowerShell 请使用 `--dir "$HOME\.agents\skills"`)*
- [ ] 打开团队主力 **Coding Agent**，提示执行 `poc-benign-hello` 检查。
- [ ] **通过标准**：断网状态下成功从内网 Verdaccio 装好 CLI，成功拉取并安装到 `~/.agents/skills/poc-benign-hello/`，且 Coding Agent 成功发现并输出 `[POC-OK] poc-benign-hello loaded from universal skills directory (v1.0.0).`。

### 验收项 5：Web ZIP 兜底下载、版本升级与 npm 增量同步

- [ ] 在 Web 页面打开 `team/poc-benign-hello` 详情页，点击下载 ZIP 快照并确认解压包含 `SKILL.md`。
- [ ] 修改本地副本中的版本号提示为 `v1.0.1`，再次执行 `skillhub publish` 发布 `1.0.1` 版本，然后在研发机执行：
  ```bash
  skillhub outdated --dir ~/.agents/skills
  skillhub upgrade team/poc-benign-hello --dir ~/.agents/skills
  ```
- [ ] （可选加测）在外网机向 `online/skills-catalog.txt` 追加新 Skill 或向 `online/npm-packages.txt` / `online/pypi-packages.txt` 追加依赖，运行 `.\online\sync-batch-delta.ps1`（或 `sync-deps.{ps1,sh}`）打出增量包，在内网执行 `./deploy/scripts/import-batch-delta.sh`（或 `./deploy/scripts/import-deps.sh`）后验证内网 `npm view <pkg> --registry http://<内网IP>:14873` 与 `curl -fsS http://<内网IP>:18081/simple/` 可见。
- [ ] **通过标准**：Web ZIP 下载、CLI 版本升级（`1.0.0` → `1.0.1`）以及增量镜像导入均无报错。

---

## 阶段 3：PoC 通过后的冷启动动作

PoC 5 条全部通过后，建议顺手把冷启动种子包发布到团队空间，并由管理员 **Promote** 到 **Global Scope**：

```bash
skillhub publish ./skills/seed/internal-skill-authoring --namespace team
skillhub publish ./skills/seed/code-review-checklist --namespace team
skillhub publish ./skills/seed/git-commit-conventions --namespace team
```

并在确认 Authentik 管理员账号可用后，修改或关闭 `deploy/.env` 中的 `BOOTSTRAP_ADMIN_ENABLED=false`。

---

## 常见内网排障速查

| 现象 | 常见原因 | 排查方式 |
|---|---|---|
| Authentik 登录跳转报 `PKIX path building failed` | 内网 Authentik 使用私有 CA，JVM 未信任 | 放置 `deploy/certs/internal-ca.crt`，运行 `./deploy/scripts/build-truststore.sh` 并启用 `SKILLHUB_JAVA_TOOL_OPTIONS` |
| Authentik 回调报 `redirect_uri_mismatch` | 反代未透传 `X-Forwarded-Proto: https` 或 Authentik 回调地址末尾/协议不一致 | 确认反代传递 `X-Forwarded-Proto`、`Host`，且 `SKILLHUB_TRUST_FORWARDED_PROTO=true`、`SKILLHUB_PUBLIC_BASE_URL` 无末尾斜杠 |
| `skill-scanner` 一直卡在扫描中或报错 | 内网 LLM URL/Model 名称有误、超时或私有 CA 未信任 | 查看 `docker compose logs skill-scanner`，确认 `SKILL_SCANNER_LLM_BASE_URL` 指向 `/v1` 且已注入 `SCANNER_SSL_CERT_FILE` |
| `npm install -g @astron-team/skillhub` 报 404 | 离线 Verdaccio 未导入初始包，或增量包缺失 `package.json` 元数据 | 检查 `deploy/verdaccio/storage` 权限（`10001:65533`）及是否用 `sync-npm-delta.sh` 导出的完整包目录 |
| CLI 连 SkillHub 报 `UNABLE_TO_VERIFY_LEAF_SIGNATURE` | 研发本机 Node 未信任内网私有 CA | 运行 `setup-client` 时传入 `--ca-cert` / `-CaCert` 设置 `NODE_EXTRA_CA_CERTS` |
