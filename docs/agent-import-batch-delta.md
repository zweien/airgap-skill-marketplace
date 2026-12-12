# 内网 Ubuntu Agent 通用批次增量导入手册

> **适用对象**：运行在**纯内网（无公网）Ubuntu 服务器**上的 AI Coding Agent。
> **适用范围**：所有由外网机 `online/sync-batch-delta.ps1` 生成的周期性批次增量包（`skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz`），可长期重复使用，无需针对每个 Skill 单独编写手册。

---

## 执行铁律（Operating Contract）

1. **纯离线执行**：严禁访问公网任何域名。
2. **禁止破坏配置**：绝不覆盖或清空现有 `deploy/.env` 和 `deploy/oidc.env`。
3. **密钥脱敏**：绝不在输出日志或最终回复中打印密码或 Token 明文。
4. **幂等可重试**：导入脚本自带版本幂等检测（已发布同版本自动跳过），任意步骤报错后修复即可直接重跑。
5. **大包扫描**。部署配置支持扫描 ZIP 包中的最多 20,000 个文件。旧部署在导入超过 500 个文件的包前，先同步 `deploy/docker-compose.yml` 和 `deploy/scanner/marketplace_scanner_app.py`，再执行 `docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --no-deps --force-recreate skill-scanner`。

---

## Step 0 — 自动定位安装目录与最新批次包（只读）

```bash
set -euo pipefail

INSTALL_DIR=""
for candidate in "/mnt/airgap-skill-marketplace" "/opt/airgap-skill-marketplace" "$(pwd)"; do
  if [[ -f "${candidate}/deploy/docker-compose.yml" && -f "${candidate}/deploy/.env" ]]; then
    INSTALL_DIR="${candidate}"
    break
  fi
done
echo "INSTALL_DIR=${INSTALL_DIR:-NOT_FOUND}"

# 自动查找最新的 skillhub-batch-delta-*.tar.gz
BATCH_ARCHIVE="$(ls -t \
  /tmp/skillhub-batch-delta-*.tar.gz \
  "${HOME}"/skillhub-batch-delta-*.tar.gz \
  "${INSTALL_DIR:-/nonexistent}"/skillhub-batch-delta-*.tar.gz \
  ./skillhub-batch-delta-*.tar.gz 2>/dev/null | head -n1 || true)"
echo "BATCH_ARCHIVE=${BATCH_ARCHIVE:-NOT_FOUND}"

if [[ -n "${INSTALL_DIR}" ]]; then
  test -x "${INSTALL_DIR}/deploy/scripts/import-batch-delta.sh" && echo "IMPORTER=OK" || echo "IMPORTER=MISSING"
  docker compose -f "${INSTALL_DIR}/deploy/docker-compose.yml" --env-file "${INSTALL_DIR}/deploy/.env" ps
fi
```

**完成判据（Step 0）**：
- 若 `INSTALL_DIR`、`BATCH_ARCHIVE` 均找到且容器处于 `Up (healthy)`，直接进入 Step 1（无需打扰操作员）。
- 若 `IMPORTER=MISSING`，提示操作员将最新版 `deploy/scripts/import-batch-delta.sh`（以及必要时 `deploy/docker-compose.yml`）同步到 `${INSTALL_DIR}`。
- 若任一路径未找到，用一句话向操作员确认路径。

---

## Step 1 — 预览批次清单（只读）

```bash
set -euo pipefail
tar -xzOf "${BATCH_ARCHIVE}" ./BATCH-MANIFEST.json 2>/dev/null || tar -xzOf "${BATCH_ARCHIVE}" BATCH-MANIFEST.json
```

确认本次批次包含的单 Skill 列表、Suite 套件列表以及是否包含 `deps-delta.tar.gz`。

---

## Step 2 — 一键执行批次增量导入与离线验收

```bash
set -euo pipefail
cd "${INSTALL_DIR}"

# 若服务器启用了本地 bootstrap 管理员，脚本会自动从 deploy/.env 读取凭据（不暴露到日志）；
# 若已禁用本地管理员仅保留 Authentik OIDC，请让操作员提供 API Token 并改用：
#   SKILLHUB_TOKEN="<token>" ./deploy/scripts/import-batch-delta.sh "${BATCH_ARCHIVE}"
./deploy/scripts/import-batch-delta.sh "${BATCH_ARCHIVE}"
```

**完成判据（Step 2）**：
- 退出码为 `0`，末尾输出 `BATCH DELTA IMPORT COMPLETED SUCCESSFULLY!`；
- 所有单 Skill 状态为 `[OK]` 或 `[SKIP]`；
- 若包含 Suite Bundle，全部进入 `SUITE_DRAFT_CREATED`（如有待审批草稿，向操作员提供 Web 审批链接）；
- 若包含 Python 依赖，Ubuntu Linux 与 Windows 10 (`win_amd64 cp313`) 离线 `pip --dry-run` 均显示 `[OK]`。

---

## Step 3 — 输出交付摘要

向操作员汇报：
1. 本次批次包文件名与内容统计（新增/跳过 Skill 数、Suite 数、依赖是否更新）；
2. 若有新创建的 Suite 草稿，给出 SkillHub Web 审核发布链接；
3. 若有新增依赖，给出当前内网 `pypiserver` 包总数及开发机一键安装示例（`skillhub install <slug>` + `pip install -r ...`）。
