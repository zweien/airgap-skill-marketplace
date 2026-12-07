# 内网 Ubuntu Agent 自动安装手册：`ppt-master` Skill 及离线 Python 依赖

> **适用对象**：运行在**纯内网（无公网）Ubuntu 服务器**上的 AI Coding Agent。
> **任务目标**：导入本次 `ppt-master-transfer.zip`（安装 `ppt-master` `v6.10.1` + 116 个离线 Python 轮子，并同步部署最新 `docker-compose.yml` 与批量增量导入脚本 `import-batch-delta.sh`）。
> **后续批量更新提示**：本次就位后，今后定期批量新增 Skill / Suite / 依赖请直接使用通用批次手册 [`docs/agent-import-batch-delta.md`](./agent-import-batch-delta.md) 与 `./deploy/scripts/import-batch-delta.sh`。

---

## 执行铁律（Operating Contract）

1. **纯离线执行**：严禁访问任何公网域名（`github.com`、`pypi.org`、`npmjs.org`、`ghcr.io` 等），所有操作仅依赖本地 `ppt-master-transfer.zip` 和已部署的内网服务。
2. **禁止覆盖已有环境配置**：绝对不要覆盖、清空或重写现有的 `deploy/.env` 或 `deploy/oidc.env`。
3. **密钥脱敏**：读取 `deploy/.env` 中的管理员密码时仅在进程内使用，严禁在终端输出、日志或最终回复中打印明文密码。
4. **门禁校验**：每一步末尾都有**完成判据（Completion Criterion）**，未通过则立即停止并向操作员报告具体报错，不要盲目跳过。
5. **已知上游扫描器限制**：`skill-scanner` 上游镜像硬编码了 ZIP 扫描上限 `MAX_ZIP_ENTRIES = 500`，而 `ppt-master` 包含 13,099 个文件（含 12,193 个 SVG 图标），因此后台 `skill-scanner` 日志出现 HTTP 400 属于预期现象。只要管理员发布后 SkillHub API 返回版本状态为 `PUBLISHED` 且可正常下载，即视为成功，不要因此回滚。

---

## Step 0 — 自动环境探测（只读，无需询问操作员）

直接执行以下探测命令，自动定位安装目录和增量传输包：

```bash
set -euo pipefail

# 1. 自动定位 SkillHub 安装目录
INSTALL_DIR=""
for candidate in "/mnt/airgap-skill-marketplace" "/opt/airgap-skill-marketplace" "$(pwd)"; do
  if [[ -f "${candidate}/deploy/docker-compose.yml" && -f "${candidate}/deploy/.env" ]]; then
    INSTALL_DIR="${candidate}"
    break
  fi
done
echo "INSTALL_DIR=${INSTALL_DIR:-NOT_FOUND}"

# 2. 自动定位增量包（zip 或已解压目录）
TRANSFER_SRC=""
for candidate in \
  "/tmp/ppt-master-transfer.zip" \
  "/tmp/ppt-master-transfer" \
  "${HOME}/ppt-master-transfer.zip" \
  "${HOME}/ppt-master-transfer" \
  "${INSTALL_DIR}/ppt-master-transfer.zip" \
  "${INSTALL_DIR}/ppt-master-transfer" \
  "$(pwd)/ppt-master-transfer.zip" \
  "$(pwd)/ppt-master-transfer"; do
  if [[ -n "${candidate}" && -e "${candidate}" ]]; then
    TRANSFER_SRC="${candidate}"
    break
  fi
done
echo "TRANSFER_SRC=${TRANSFER_SRC:-NOT_FOUND}"

# 3. 检查基础工具与容器运行状态
docker --version
docker compose version
python3 --version
command -v unzip >/dev/null && echo "unzip=OK" || echo "unzip=MISSING (will use python3 zipfile)"

if [[ -n "${INSTALL_DIR}" ]]; then
  docker compose -f "${INSTALL_DIR}/deploy/docker-compose.yml" --env-file "${INSTALL_DIR}/deploy/.env" ps
fi
```

**完成判据（Step 0）**：
- 若 `INSTALL_DIR` 与 `TRANSFER_SRC` 均已自动定位，**不要打扰操作员，直接进入 Step 1**。
- 仅当二者任一为 `NOT_FOUND` 时，用一句话向操作员确认缺失的路径后再继续。

---

## Step 1 — 解压增量包并更新 Compose 与 PyPI 导入脚本

```bash
set -euo pipefail

# 使用 Step 0 定位到的实际路径
INSTALL_DIR="${INSTALL_DIR:-/mnt/airgap-skill-marketplace}"
TRANSFER_SRC="${TRANSFER_SRC:-/tmp/ppt-master-transfer.zip}"
WORK_DIR="$(mktemp -d /tmp/ppt-master-work.XXXXXX)"

if [[ -f "${TRANSFER_SRC}" ]]; then
  python3 -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    zf.extractall(sys.argv[2])
' "${TRANSFER_SRC}" "${WORK_DIR}"
  TRANSFER_DIR="${WORK_DIR}/ppt-master-transfer"
else
  TRANSFER_DIR="${TRANSFER_SRC}"
fi

# 校验包内核心文件完整
for required in \
  "ppt-master-6.10.1-5f8021c.zip" \
  "deps-delta-20261207-054229.tar.gz" \
  "deps-delta-20261207-054229.tar.gz.sha256" \
  "deploy/docker-compose.yml" \
  "deploy/scripts/import-pypi-delta.sh"; do
  test -f "${TRANSFER_DIR}/${required}" || { echo "MISSING: ${required}" >&2; exit 1; }
done

cd "${INSTALL_DIR}"
TS="$(date +%Y%m%d-%H%M%S)"
cp -a deploy/docker-compose.yml "deploy/docker-compose.yml.bak.${TS}"
cp -a deploy/scripts/import-pypi-delta.sh "deploy/scripts/import-pypi-delta.sh.bak.${TS}"

# 更新配置与导入脚本（不触碰 deploy/.env）
cp "${TRANSFER_DIR}/deploy/docker-compose.yml" deploy/docker-compose.yml
cp "${TRANSFER_DIR}/deploy/scripts/import-pypi-delta.sh" deploy/scripts/import-pypi-delta.sh
if [[ -f "${TRANSFER_DIR}/deploy/scripts/import-batch-delta.sh" ]]; then
  cp "${TRANSFER_DIR}/deploy/scripts/import-batch-delta.sh" deploy/scripts/import-batch-delta.sh
fi
if [[ -f "${TRANSFER_DIR}/deploy/scripts/import-suite-bundle.sh" ]]; then
  cp -a deploy/scripts/import-suite-bundle.sh "deploy/scripts/import-suite-bundle.sh.bak.${TS}" 2>/dev/null || true
  cp "${TRANSFER_DIR}/deploy/scripts/import-suite-bundle.sh" deploy/scripts/import-suite-bundle.sh
fi
chmod +x deploy/scripts/*.sh

# 若现有 deploy/.env 显式设置了过小的 SKILLHUB_PUBLISH_MAX_FILE_COUNT，则安全调高至 20000
if grep -qE '^SKILLHUB_PUBLISH_MAX_FILE_COUNT=' deploy/.env; then
  CUR_MAX="$(grep -E '^SKILLHUB_PUBLISH_MAX_FILE_COUNT=' deploy/.env | tail -n1 | cut -d= -f2 | tr -d '[:space:]')"
  if [[ "${CUR_MAX}" =~ ^[0-9]+$ ]] && (( CUR_MAX < 20000 )); then
    sed -i 's/^SKILLHUB_PUBLISH_MAX_FILE_COUNT=.*/SKILLHUB_PUBLISH_MAX_FILE_COUNT=20000/' deploy/.env
    echo "Raised SKILLHUB_PUBLISH_MAX_FILE_COUNT from ${CUR_MAX} to 20000 in deploy/.env"
  fi
fi

# 验证最终合并的 Compose 配置无语法错误
docker compose -f deploy/docker-compose.yml --env-file deploy/.env config -q
echo "Step 1 OK | TRANSFER_DIR=${TRANSFER_DIR}"
```

**完成判据（Step 1）**：
- 5 个核心文件均存在，原有文件已备份，`docker compose ... config -q` 退出码为 `0`。

---

## Step 2 — 导入 `ppt-master` 离线 Python 依赖包

```bash
set -euo pipefail
cd "${INSTALL_DIR}"

./deploy/scripts/import-deps.sh "${TRANSFER_DIR}/deps-delta-20261207-054229.tar.gz"
```

**完成判据（Step 2）**：
- SHA256 校验通过，输出 `ALL DEPENDENCIES IMPORTED SUCCESSFULLY!`，且 `deploy/pypi/packages/` 包含新增的 `.whl` 文件。

---

## Step 3 — 重建 `server` 与 `pypiserver` 容器

使 `SKILLHUB_PUBLISH_MAX_FILE_COUNT=20000` 和 `pypiserver --backend simple-dir` 立即生效：

```bash
set -euo pipefail
cd "${INSTALL_DIR}"

docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --wait server pypiserver

# 读取实际端口（默认 API=18080, PyPI=18081）
API_PORT="$(grep -E '^API_PORT=' deploy/.env | tail -n1 | cut -d= -f2 | tr -d '[:space:]' || true)"
PYPI_PORT="$(grep -E '^PYPI_PORT=' deploy/.env | tail -n1 | cut -d= -f2 | tr -d '[:space:]' || true)"
API_PORT="${API_PORT:-18080}"
PYPI_PORT="${PYPI_PORT:-18081}"

curl -fsS "http://127.0.0.1:${API_PORT}/actuator/health"
echo ""
curl -fsS "http://127.0.0.1:${PYPI_PORT}/health" >/dev/null
curl -fsS "http://127.0.0.1:${PYPI_PORT}/simple/python-pptx/" | grep -q "python_pptx-"
curl -fsS "http://127.0.0.1:${PYPI_PORT}/simple/pyyaml/" | grep -q "cp313"
echo "Step 3 OK | API_PORT=${API_PORT} | PYPI_PORT=${PYPI_PORT}"
```

**完成判据（Step 3）**：
- `server` 与 `pypiserver` 均为 `healthy`；
- `/actuator/health` 返回 `UP`；
- `pypiserver` `/simple/python-pptx/` 与 `/simple/pyyaml/` 返回有效 `.whl` 链接（含 `cp313`）。

---

## Step 4 — 发布 `ppt-master` v6.10.1 到 SkillHub（幂等）

使用 Python 读取 `deploy/.env` 中的管理员凭据并在内存内完成登录与发布（避免密码出现在命令行参数、历史记录或日志中）：

```bash
set -euo pipefail
cd "${INSTALL_DIR}"

python3 - "${INSTALL_DIR}/deploy/.env" "${TRANSFER_DIR}/ppt-master-6.10.1-5f8021c.zip" <<'PY'
import http.cookiejar
import json
import pathlib
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

env_path = pathlib.Path(sys.argv[1])
zip_path = pathlib.Path(sys.argv[2])

env = {}
for raw in env_path.read_text(encoding="utf-8").splitlines():
    line = raw.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    k, v = line.split("=", 1)
    env[k.strip()] = v.strip().strip('"').strip("'")

api_port = env.get("API_PORT", "18080")
base = f"http://127.0.0.1:{api_port}"
username = env.get("BOOTSTRAP_ADMIN_USERNAME", "admin")
password = env.get("BOOTSTRAP_ADMIN_PASSWORD", "")

# 1. 幂等检查：如 6.10.1 已是 PUBLISHED 则直接跳过
try:
    with urllib.request.urlopen(f"{base}/api/v1/skills/global/ppt-master", timeout=10) as resp:
        info = json.loads(resp.read().decode("utf-8"))
        pv = (info.get("data") or {}).get("publishedVersion") or {}
        if pv.get("version") == "6.10.1" and pv.get("status") == "PUBLISHED":
            print("ppt-master v6.10.1 is already PUBLISHED; skipping upload.")
            sys.exit(0)
except urllib.error.HTTPError as e:
    if e.code != 404:
        raise

if not password:
    print("ERROR: BOOTSTRAP_ADMIN_PASSWORD is empty in deploy/.env; please publish via Web UI.", file=sys.stderr)
    sys.exit(2)

# 2. 使用临时文件执行登录 + multipart 上传（不泄露密码）
with tempfile.TemporaryDirectory() as td:
    cookie_jar = pathlib.Path(td) / "cookies.txt"
    login_json = pathlib.Path(td) / "login.json"
    login_json.write_text(json.dumps({"username": username, "password": password}), encoding="utf-8")

    subprocess.run(
        ["curl", "-fsS", "-c", str(cookie_jar), "-b", str(cookie_jar), f"{base}/api/v1/auth/providers"],
        check=True,
        stdout=subprocess.DEVNULL,
    )

    def read_xsrf() -> str:
        for line in cookie_jar.read_text(encoding="utf-8").splitlines():
            parts = line.split("\t")
            if len(parts) >= 7 and parts[5] == "XSRF-TOKEN":
                return parts[6]
        raise RuntimeError("XSRF-TOKEN cookie not found")

    login_out = subprocess.run(
        [
            "curl", "-fsS", "-c", str(cookie_jar), "-b", str(cookie_jar),
            "-X", "POST", f"{base}/api/v1/auth/local/login",
            "-H", "Content-Type: application/json",
            "-H", f"X-XSRF-TOKEN: {read_xsrf()}",
            "--data-binary", f"@{login_json}",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    login_data = json.loads(login_out.stdout)
    if login_data.get("code") != 0:
        raise RuntimeError(f"Admin login failed: {login_data.get('msg')}")

    pub_out = subprocess.run(
        [
            "curl", "-fsS", "-c", str(cookie_jar), "-b", str(cookie_jar),
            "-X", "POST", f"{base}/api/v1/skills/global/publish",
            "-H", f"X-XSRF-TOKEN: {read_xsrf()}",
            "-F", f"file=@{zip_path};type=application/zip",
            "-F", "visibility=PUBLIC",
            "-F", "confirmWarnings=true",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    pub_data = json.loads(pub_out.stdout)
    if pub_data.get("code") != 0:
        raise RuntimeError(f"Publish failed: {pub_data}")
    d = pub_data.get("data") or {}
    print(f"Published: slug={d.get('slug')} version={d.get('version')} status={d.get('status')} fileCount={d.get('fileCount')}")
    assert d.get("status") == "PUBLISHED", f"Unexpected status: {d}"
    assert d.get("fileCount") == 13099, f"Unexpected fileCount: {d}"
PY
```

> 若服务器已禁用 `BOOTSTRAP_ADMIN_ENABLED` 或管理员密码已改为仅 OIDC 登录，请通知操作员直接在 SkillHub Web 页面上传 `${TRANSFER_DIR}/ppt-master-6.10.1-5f8021c.zip`，在扩展名警告弹窗中点击“确认发布”，随后继续执行 Step 5。

**完成判据（Step 4）**：
- 输出 `status=PUBLISHED` 且 `fileCount=13099`（或已存在 `v6.10.1` `PUBLISHED`）。

---

## Step 5 — 端到端离线验证（下载 + 完整性校验 + 双平台离线 `pip --dry-run`）

```bash
set -euo pipefail
cd "${INSTALL_DIR}"

API_PORT="$(grep -E '^API_PORT=' deploy/.env | tail -n1 | cut -d= -f2 | tr -d '[:space:]' || true)"
PYPI_PORT="$(grep -E '^PYPI_PORT=' deploy/.env | tail -n1 | cut -d= -f2 | tr -d '[:space:]' || true)"
API_PORT="${API_PORT:-18080}"
PYPI_PORT="${PYPI_PORT:-18081}"

VERIFY_DIR="$(mktemp -d /tmp/ppt-master-verify.XXXXXX)"
trap 'rm -rf "${VERIFY_DIR}" "${WORK_DIR:-}"' EXIT

# 1. 从 SkillHub 下载已发布包并校验全部 13,099 文件与 attribution_guard.py
curl -fsSL "http://127.0.0.1:${API_PORT}/api/v1/skills/global/ppt-master/versions/6.10.1/download" \
  -o "${VERIFY_DIR}/ppt-master.zip"

python3 - "${VERIFY_DIR}/ppt-master.zip" "${VERIFY_DIR}/skill" <<'PY'
import pathlib, subprocess, sys, zipfile
z, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
with zipfile.ZipFile(z) as zf:
    zf.extractall(out)
    n = len(zf.namelist())
    print(f"Downloaded ZIP extracted entries: {n}")
    assert n == 13099, f"Expected 13099 entries, got {n}"
r = subprocess.run(["python3", str(out / "scripts" / "attribution_guard.py")], capture_output=True, text=True)
print(f"attribution_guard.py exit={r.returncode}")
assert r.returncode == 0, f"attribution_guard failed: {r.stderr}"
PY

# 2. 纯离线校验：本机 Ubuntu Python 3.13 + Windows 10 (win_amd64 cp313) 均可从内网 PyPI 解析全部依赖
if python3 -m pip --version >/dev/null 2>&1; then
  echo "==> [Verify 1/2] Offline pip --dry-run (Ubuntu Linux $(python3 -V))..."
  python3 -m pip install --dry-run --no-cache-dir \
    --index-url "http://127.0.0.1:${PYPI_PORT}/simple/" \
    --trusted-host 127.0.0.1 \
    -r "${VERIFY_DIR}/skill/requirements.txt" >/dev/null
  echo "Ubuntu Linux offline pip --dry-run: PASS"

  echo "==> [Verify 2/2] Offline pip --dry-run (Windows 10 win_amd64 Python 3.13)..."
  python3 -m pip install --dry-run --no-cache-dir \
    --only-binary=:all: --platform win_amd64 --python-version 3.13 --implementation cp \
    --index-url "http://127.0.0.1:${PYPI_PORT}/simple/" \
    --trusted-host 127.0.0.1 \
    -r "${VERIFY_DIR}/skill/requirements.txt" >/dev/null
  echo "Windows 10 win_amd64 cp313 offline pip --dry-run: PASS"
else
  echo "NOTE: host python3 has no pip module; checking pypiserver index directly..."
  for pkg in pyyaml python-pptx xlsxwriter skia-pathops uharfbuzz pymupdf mammoth markdownify ebooklib nbconvert openpyxl pillow numpy requests beautifulsoup4 curl-cffi edge-tts google-genai flask; do
    curl -fsS "http://127.0.0.1:${PYPI_PORT}/simple/${pkg}/" | grep -q "\.whl" || { echo "MISSING wheel for ${pkg}" >&2; exit 1; }
  done
  echo "All 19 direct packages present in pypiserver Simple index: PASS"
fi
```

**完成判据（Step 5）**：
- 下载解压文件数为 `13099`，`attribution_guard.py` 退出码为 `0`；
- Ubuntu Linux 与 Windows 10（`win_amd64` Python 3.13）离线 `pip --dry-run` 均返回 `PASS`（若宿主机未装 `pip`，19 个直接依赖包的 `/simple/<pkg>/` 均含 `.whl`）。

---

## Step 6 — 输出最终交付摘要

全部通过后，向操作员汇报以下简要结果：
1. `deploy/docker-compose.yml` 与 `deploy/scripts/import-pypi-delta.sh` 已更新（附备份文件名），`deploy/.env` 原有配置保留未破坏。
2. 内网 `pypiserver` 当前可服务的包文件总数（`find deploy/pypi/packages -maxdepth 1 -type f | wc -l`）。
3. `ppt-master` `v6.10.1` 已发布为 `PUBLIC / PUBLISHED`（13,099 文件，`attribution_guard.py` 通过），以及 Linux / Windows 离线依赖验证结果。
4. 附上内网开发机安装命令：
   - **Windows 10**：
     ```bat
     skillhub install ppt-master
     pip install -r "%USERPROFILE%\.agents\skills\ppt-master\requirements.txt"
     ```
   - **Ubuntu**：
     ```bash
     skillhub install ppt-master
     pip install -r ~/.agents/skills/ppt-master/requirements.txt
     ```
