(function () {
  "use strict";

  const cfg = Object.assign(
    {
      siteTitle: "内网研发镜像站 & Skill 市场",
      siteSubtitle: "纯离线 Agent Skill 市场、npm (Verdaccio) 与 PyPI (pypiserver) 统一接入导航",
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
  setText("nav-title", cfg.siteTitle);
  setText("hero-title", cfg.siteTitle);
  setText("hero-subtitle", cfg.siteSubtitle);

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
  const heroBtn = document.getElementById("hero-skillhub-link");
  if (heroBtn) heroBtn.setAttribute("href", urls.skillhub);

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

  setText(
    "cmd-pip-once",
    `pip install -i "${urls.pypi}"${trustedFlag} python-pptx openpyxl pymupdf`
  );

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

  // Copy helper (works on plain HTTP intranets without navigator.clipboard too!)
  function copyText(text, btn) {
    const done = () => {
      const orig = btn.textContent;
      btn.textContent = "已复制 ✓";
      setTimeout(() => (btn.textContent = orig), 1500);
    };
    if (navigator.clipboard && window.isSecureContext) {
      navigator.clipboard.writeText(text).then(done).catch(() => fallbackCopy(text, done));
    } else {
      fallbackCopy(text, done);
    }
  }

  function fallbackCopy(text, cb) {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    try {
      document.execCommand("copy");
      cb();
    } finally {
      document.body.removeChild(ta);
    }
  }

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

  const runtimeBase = new URL("./downloads/runtimes/", window.location.href);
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

  // Light / dark theme toggle
  const toggleBtn = document.getElementById("theme-toggle");
  const savedTheme = localStorage.getItem("portal-theme") || "light";
  const applyTheme = (theme) => {
    document.documentElement.setAttribute("data-theme", theme);
    if (toggleBtn) toggleBtn.textContent = theme === "dark" ? "浅色模式" : "深色模式";
  };
  applyTheme(savedTheme);
  if (toggleBtn) {
    toggleBtn.addEventListener("click", () => {
      const next = document.documentElement.getAttribute("data-theme") === "dark" ? "light" : "dark";
      localStorage.setItem("portal-theme", next);
      applyTheme(next);
    });
  }
})();
