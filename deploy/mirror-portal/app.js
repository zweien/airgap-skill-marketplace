(function () {
  "use strict";

  const cfg = Object.assign(
    {
      siteTitle: "内网研发镜像站 & Skill 市场",
      orgNotice: "",
      skillhubUrl: "",
      npmRegistryUrl: "",
      pypiIndexUrl: "",
      skillhubPort: 18088,
      npmPort: 14873,
      pypiPort: 18081,
      pythonVersions: "3.12 / 3.13",
      nodeVersion: "18+ / 24 LTS",
      adminContact: "平台管理员"
    },
    window.PORTAL_CONFIG || {}
  );

  const proto = window.location.protocol === "https:" ? "https:" : "http:";
  const host = window.location.hostname || "127.0.0.1";
  const portalOrigin = window.location.origin.replace(/\/$/, "");

  const urls = {
    skillhub: (cfg.skillhubUrl || `${proto}//${host}:${cfg.skillhubPort}`).replace(/\/$/, ""),
    npm: (cfg.npmRegistryUrl || `${proto}//${host}:${cfg.npmPort}`).replace(/\/$/, ""),
    pypi: (() => {
      const raw = (cfg.pypiIndexUrl || `${proto}//${host}:${cfg.pypiPort}/simple/`).replace(/\/$/, "");
      return raw.endsWith("/simple") ? `${raw}/` : `${raw}/simple/`;
    })()
  };

  let pypiHost = host;
  try {
    pypiHost = new URL(urls.pypi).hostname;
  } catch (_) {}

  // Populate titles & metadata
  document.title = cfg.siteTitle;
  const setText = (id, val) => {
    const el = document.getElementById(id);
    if (el) el.textContent = val;
  };

  const noticeEl = document.getElementById("org-notice");
  if (noticeEl) {
    if (cfg.orgNotice) {
      noticeEl.textContent = cfg.orgNotice;
    } else {
      noticeEl.style.display = "none";
    }
  }

  document.querySelectorAll("[data-meta='python']").forEach((el) => (el.textContent = cfg.pythonVersions));
  document.querySelectorAll("[data-meta='node']").forEach((el) => (el.textContent = cfg.nodeVersion));
  document.querySelectorAll("[data-meta='admin']").forEach((el) => (el.textContent = cfg.adminContact));

  // Populate URLs & links
  document.querySelectorAll("[data-url]").forEach((el) => {
    const key = el.getAttribute("data-url");
    if (urls[key]) el.textContent = urls[key];
  });
  document.querySelectorAll("[data-href]").forEach((el) => {
    const key = el.getAttribute("data-href");
    if (urls[key]) el.setAttribute("href", urls[key]);
  });

  // Populate copyable command blocks
  const isHttpPypi = urls.pypi.startsWith("http://");
  const trustedFlag = isHttpPypi ? ` --trusted-host ${pypiHost}` : "";

  setText(
    "cmd-setup-win",
    [
      "powershell -ExecutionPolicy Bypass -File .\\setup-client.ps1 `",
      `  -SkillHubUrl "${urls.skillhub}" \``,
      `  -NpmRegistry "${urls.npm}" \``,
      `  -PypiIndexUrl "${urls.pypi}"`
    ].join("\n")
  );

  setText(
    "cmd-setup-ubuntu",
    [
      `curl -fsSL "${portalOrigin}/downloads/client/setup-client.sh" -o setup-client.sh`,
      "chmod +x setup-client.sh",
      "./setup-client.sh \\",
      `  --skillhub-url "${urls.skillhub}" \\`,
      `  --npm-registry "${urls.npm}" \\`,
      `  --pypi-index-url "${urls.pypi}"`
    ].join("\n")
  );

  const pipGlobalLines = [`pip config set global.index-url "${urls.pypi}"`];
  if (isHttpPypi) {
    pipGlobalLines.push(`pip config set global.trusted-host "${pypiHost}"`);
  }
  pipGlobalLines.push("pip config list");
  setText("cmd-pip-global", pipGlobalLines.join("\n"));
  const runtimeBase = new URL("./downloads/runtimes/", window.location.href);
  const pythonBase = new URL("python/", runtimeBase);
  const uvOS = document.getElementById("uv-os");
  let hasPythonMirror = false;
  if (uvOS) {
    document.getElementById("uv-wheels").href = urls.pypi + "uv/";
    uvOS.value = /Linux/.test(navigator.platform) ? "linux" : "win";
    uvOS.onchange = () => {
      const win = uvOS.value === "win";
      const quote = s => "'" + s.replaceAll("'", win ? "''" : "'\\''") + "'";
      const command = win ? "python .\\setup-uv.py" : "python3 ./setup-uv.py";
      setText("uv-install", command + " --index-url " + quote(urls.pypi)
        + (hasPythonMirror ? " --python-mirror " + quote(pythonBase.href) : ""));
      setText("uv-config-path", win ? "%APPDATA%\\uv\\uv.toml" : "~/.config/uv/uv.toml");
    };
    uvOS.onchange();
    setText("uv-env", "uv --version\nuvx --version");
    setText("uv-demo", "uv init\nuv add openpyxl==3.1.5\nuv run python -c \"import openpyxl; print(openpyxl.__version__)\"");
  }

  setText(
    "cmd-npm-scoped",
    [
      `npm config set --location=user "@astron-team:registry=${urls.npm}"`,
      `npm install -g @astron-team/skillhub --registry "${urls.npm}" --no-audit --no-fund`
    ].join("\n")
  );

  setText(
    "cmd-npm-global",
    [
      `npm config set --location=user "registry=${urls.npm}" "@astron-team:registry=${urls.npm}"`,
      "npm install -g @astron-team/skillhub --no-audit --no-fund"
    ].join("\n")
  );

  setText(
    "cmd-skillhub-daily",
    [
      "# 1. 登录内网 SkillHub（支持 SSO / 浏览器授权）",
      "skillhub login",
      "skillhub whoami",
      "",
      "# 2. 搜索与安装 Skill（默认安装到通用全局目录 ~/.agents/skills）",
      'skillhub search ""',
      "skillhub install global/ppt-master --dir ~/.agents/skills",
      "",
      "# 3. 如 Skill 附带 Python 依赖，直接走内网 PyPI 离线安装",
      "pip install -r ~/.agents/skills/ppt-master/requirements.txt",
      "",
      "# 4. 安装整套 Skill Suite / 检查并升级已装 Skill",
      "skillhub suite install @global/dyz-gongwen-skills --dir ~/.agents/skills",
      "skillhub outdated --dir ~/.agents/skills",
      "skillhub upgrade global/ppt-master --dir ~/.agents/skills"
    ].join("\n")
  );

  window.portal = { cfg, urls, trustedFlag };

  document.querySelectorAll(".copy-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      const pre = btn.parentElement.querySelector("pre");
      if (pre) copyText(pre.textContent, btn);
    });
  });

  document.querySelectorAll("[data-copy-url]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const key = btn.getAttribute("data-copy-url");
      if (urls[key]) copyText(urls[key], btn);
    });
  });

  // Tab switching
  function activateTab(tabId) {
    const btn = document.querySelector(`.tab-btn[data-tab="${tabId}"]`);
    if (!btn) return;
    const group = btn.parentElement;
    const panel = group.parentElement;
    group.querySelectorAll(".tab-btn").forEach((b) => b.classList.toggle("active", b === btn));
    panel.querySelectorAll(".tab-pane").forEach((p) => p.classList.toggle("active", p.id === tabId));
  }

  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.addEventListener("click", () => activateTab(btn.getAttribute("data-tab")));
  });

  document.querySelectorAll("[data-jump-tab]").forEach((link) => {
    link.addEventListener("click", () => activateTab(link.getAttribute("data-jump-tab")));
  });
  if (new URLSearchParams(location.search).get("tool") === "uv") activateTab("manual-uv");

  // Show CA download button only if deploy/certs/internal-ca.crt is actually present
  fetch("./downloads/internal-ca.crt", { method: "HEAD" })
    .then((resp) => {
      if (resp.ok) {
        ["ca-download-win", "ca-download-linux"].forEach((id) => {
          const el = document.getElementById(id);
          if (el) el.style.display = "inline-flex";
        });
      }
    })
    .catch(() => {});

  function pythonPanel(index) {
    const panel = document.getElementById("python-runtime");
    if (!panel || !/^\d{8}$/.test(index.build)) return;
    const platforms = document.getElementById("python-os");
    const choices = document.getElementById("python-versions");
    const link = document.getElementById("python-download");
    const files = index.files.filter(f => /^3\.\d+\.\d+$/.test(f.version)
      && /^cpython-[A-Za-z0-9._+-]+\.tar\.gz$/.test(f.name) && /^[a-f0-9]{64}$/.test(f.sha256));
    let version = files.find(f => f.version.startsWith("3.12."))?.version;
    platforms.value = /Linux/.test(navigator.platform) ? "linux" : "win";
    function redraw() {
      const win = platforms.value === "win";
      const options = files.filter(f => f.os === platforms.value);
      const f = options.find(f => f.version === version) || options[0];
      if (!f) return;
      version = f.version;
      choices.replaceChildren(...options.map(item => {
        const b = document.createElement("button");
        b.type = "button";
        b.className = "filter";
        b.setAttribute("aria-pressed", item === f);
        b.textContent = item.version;
        b.onclick = () => {
          version = item.version;
          redraw();
          choices.querySelector('[aria-pressed="true"]').focus();
        };
        return b;
      }));
      link.href = new URL(index.build + "/" + encodeURIComponent(f.name), pythonBase).href;
      link.download = f.name;
      link.textContent = "下载 tar.gz · " + (f.bytes / 1048576).toFixed(1) + " MB";
      setText("python-name", "CPython " + version + (win ? " · Windows x64" : " · Linux x64 (glibc)"));
      setText("python-note", version.startsWith("3.12.") ? "推荐用于档案项目，已配套 Windows 开发依赖。" :
        version.startsWith("3.13.") ? "常规采集覆盖此版本，安装前请核对依赖。" : "此处提供解释器，部分扩展库可能需要单独申请。");
      setText("python-sha", "SHA-256  " + f.sha256);
      const folder = "cpython-" + version;
      setText("python-install", "uv python install --no-bin " + (win ? "--no-registry " : "") + version);
      setText("python-switch", "uv python pin " + version + "\nuv run python --version");
      setText("python-unpack", win ? [
        "$file = '" + f.name + "'",
        "if ((Get-FileHash $file -Algorithm SHA256).Hash -ne '" + f.sha256 + "') { throw 'SHA-256 mismatch' }",
        "New-Item -ItemType Directory -Path " + folder + " -ErrorAction Stop | Out-Null",
        "tar -xzf $file -C " + folder,
        ".\\" + folder + "\\python\\python.exe --version"
      ].join("\n") : [
        "echo '" + f.sha256 + "  " + f.name + "' | sha256sum -c - &&",
        "mkdir " + folder + " && tar -xzf '" + f.name + "' -C " + folder + " &&",
        "./" + folder + "/python/bin/python3 --version"
      ].join("\n"));
      panel.hidden = false;
    }
    if (version && uvOS) {
      hasPythonMirror = true;
      uvOS.onchange();
      setText("uv-runtime-help", "缺少所选版本时，uv 会从本站下载 Python。");
      setText("uv-demo", "uv init --python " + version
        + "\nuv add openpyxl==3.1.5\nuv run python -c \"import openpyxl; print(openpyxl.__version__)\"");
    }
    platforms.onchange = redraw;
    redraw();
  }
  fetch(new URL("index.json", pythonBase), {cache:"no-store"})
    .then(r => r.ok ? r.json() : null).then(data => { if (data) pythonPanel(data); })
    .catch(() => { /* Older deployments may only have Skill runtimes. */ });
  const browserMirror = new URL("playwright", runtimeBase).href;
  fetch(new URL("index.json", runtimeBase), { cache: "no-store" })
    .then((response) => {
      if (!response.ok) throw new Error("Runtime downloads unavailable");
      return response.json();
    })
    .then((index) => {
      const list = document.getElementById("runtime-files");
      for (const file of index.files) {
        if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(file.path)) continue;
        const item = document.createElement("li");
        const link = document.createElement("a");
        link.href = new URL(file.path, runtimeBase).href;
        link.download = file.path;
        link.textContent = file.title;
        item.append(link);
        if (file.bytes >= 1024 * 1024) {
          item.append(`（${(file.bytes / (1024 * 1024)).toFixed(1)} MiB）`);
        }
        list.append(item);
      }
      if (index.playwrightVersions.length) {
        const browserArgs = index.chromiumHeadlessOnly ? "chromium --only-shell" : "chromium";
        const nodeCommand = `node ./node_modules/playwright/cli.js install ${browserArgs}`;
        setText("cmd-runtime-win", `$env:PLAYWRIGHT_DOWNLOAD_HOST = '${browserMirror}'\n$env:PLAYWRIGHT_CHROMIUM_DOWNLOAD_HOST = $env:PLAYWRIGHT_DOWNLOAD_HOST\nif (Test-Path ./node_modules/playwright/cli.js) {\n  ${nodeCommand}\n} else {\n  python -m playwright install ${browserArgs}\n}`);
        setText("cmd-runtime-linux", `export PLAYWRIGHT_DOWNLOAD_HOST='${browserMirror}'\nexport PLAYWRIGHT_CHROMIUM_DOWNLOAD_HOST="$PLAYWRIGHT_DOWNLOAD_HOST"\nif [ -f ./node_modules/playwright/cli.js ]; then\n  ${nodeCommand}\nelse\n  python3 -m playwright install ${browserArgs}\nfi`);
        const mode = index.chromiumHeadlessOnly ? " Chromium Headless Shell" : " Chromium";
        const platforms = index.playwrightPlatforms.join("、");
        setText("runtime-status", `发布批次 ${index.release}。浏览器镜像提供 Playwright ${index.playwrightVersions.join("、")} 的${mode}（${platforms}）。`);
        document.querySelector('[data-tab="runtime-win"]').hidden = !index.playwrightPlatforms.includes("Windows x64");
        const linuxTab = document.querySelector('[data-tab="runtime-linux"]');
        linuxTab.hidden = !index.playwrightPlatforms.includes("Linux x64");
        if (index.playwrightPlatforms[0] === "Linux x64") activateTab("runtime-linux");
      } else {
        document.getElementById("runtime-playwright").hidden = true;
        setText("runtime-status", `发布批次 ${index.release}。`);
      }
      document.getElementById("runtime-downloads").hidden = false;
    })
    .catch(() => setText("runtime-status", "本站尚未导入离线安装包。请联系平台管理员。"));

})();
