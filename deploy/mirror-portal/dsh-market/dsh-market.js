(function () {
  "use strict";

  const cfg = Object.assign(
    {
      npmRegistryUrl: "",
      npmPort: 14873
    },
    window.PORTAL_CONFIG || {}
  );

  const proto = window.location.protocol === "https:" ? "https:" : "http:";
  const host = window.location.hostname || "127.0.0.1";
  const npmUrl = (cfg.npmRegistryUrl || `${proto}//${host}:${cfg.npmPort}`).replace(/\/$/, "");
  const indexUrl = new URL("./index.json", window.location.href).href;

  // Theme sync with main mirror-portal
  const themeBtn = document.getElementById("theme-toggle");
  function applyTheme(theme) {
    document.documentElement.setAttribute("data-theme", theme);
    if (themeBtn) themeBtn.textContent = theme === "dark" ? "浅色模式" : "深色模式";
    try {
      localStorage.setItem("portal-theme", theme);
    } catch (_) {}
  }
  const savedTheme = (() => {
    try {
      return localStorage.getItem("portal-theme");
    } catch (_) {
      return null;
    }
  })();
  applyTheme(savedTheme || (window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light"));
  if (themeBtn) {
    themeBtn.addEventListener("click", () => {
      const cur = document.documentElement.getAttribute("data-theme");
      applyTheme(cur === "dark" ? "light" : "dark");
    });
  }

  // Clipboard helper (works on plain HTTP intranets)
  function copyText(text, btn) {
    const done = () => {
      if (!btn) return;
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

  // Populate intranet setup blocks
  const npmrcEl = document.getElementById("cmd-dsh-npmrc");
  if (npmrcEl) {
    npmrcEl.textContent = `registry=${npmUrl}\nminimum-release-age=0`;
  }
  const indexUrlEl = document.getElementById("dsh-index-url");
  if (indexUrlEl) {
    indexUrlEl.textContent = indexUrl;
  }

  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const targetId = btn.getAttribute("data-copy-target");
      const el = document.getElementById(targetId);
      if (el) copyText(el.textContent.trim(), btn);
    });
  });

  // State
  let marketData = null;
  let activeCategory = "all";
  let searchQuery = "";
  const selectedPlugins = new Set();

  const searchInput = document.getElementById("search-input");
  const catPillsEl = document.getElementById("cat-pills");
  const gridEl = document.getElementById("plugin-grid");
  const countEl = document.getElementById("plugin-count");
  const copySelectedBtn = document.getElementById("btn-copy-selected");
  const selectAllBtn = document.getElementById("btn-select-all");
  const clearSelectBtn = document.getElementById("btn-clear-select");

  function loc(obj, fallback) {
    if (!obj) return fallback || "";
    if (typeof obj === "string") return obj;
    return obj.zh || obj.en || fallback || "";
  }

  function iconGlyph(name) {
    const clean = name.replace(/^@[^/]+\//, "").replace(/^dsh-/, "");
    return clean.slice(0, 2).toUpperCase();
  }

  function updateBatchControls(visiblePlugins) {
    const total = marketData ? marketData.plugins.length : 0;
    const shown = visiblePlugins.length;
    const selCount = selectedPlugins.size;
    if (countEl) {
      countEl.textContent = `显示 ${shown} / ${total} 个插件` + (selCount > 0 ? `（已勾选 ${selCount} 个）` : "");
    }
    if (copySelectedBtn) {
      const targets = selCount > 0 ? Array.from(selectedPlugins) : visiblePlugins.map((p) => p.name);
      copySelectedBtn.textContent = selCount > 0
        ? `复制已选安装命令 (${selCount})`
        : `复制全部安装命令 (${targets.length})`;
      copySelectedBtn.disabled = targets.length === 0;
    }
    if (clearSelectBtn) {
      clearSelectBtn.style.display = selCount > 0 ? "inline-flex" : "none";
    }
  }

  function renderCategories() {
    if (!catPillsEl || !marketData) return;
    catPillsEl.innerHTML = "";
    const categories = (marketData.metadata && marketData.metadata.categories) || {};
    const items = [{ id: "all", label: "全部" }];
    Object.keys(categories).forEach((id) => {
      items.push({ id, label: loc(categories[id].title, id) });
    });

    items.forEach((item) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "cat-pill" + (activeCategory === item.id ? " active" : "");
      btn.textContent = item.label;
      btn.addEventListener("click", () => {
        activeCategory = item.id;
        renderCategories();
        renderPlugins();
      });
      catPillsEl.appendChild(btn);
    });
  }

  function getPluginCategory(p) {
    return (p.metadata && p.metadata.category) || p.category || "";
  }

  function getPluginLabels(p) {
    return (p.metadata && Array.isArray(p.metadata.labels) ? p.metadata.labels : null) || p.labels || [];
  }

  function getVisiblePlugins() {
    if (!marketData || !Array.isArray(marketData.plugins)) return [];
    const q = searchQuery.trim().toLowerCase();
    return marketData.plugins.filter((p) => {
      if (activeCategory !== "all" && getPluginCategory(p) !== activeCategory) return false;
      if (!q) return true;
      const haystack = [
        p.name,
        loc(p.title),
        p.title && p.title.en,
        loc(p.description),
        p.description && p.description.en,
        ...(p.keywords || []),
        p.intranetNote || ""
      ]
        .filter(Boolean)
        .join(" ")
        .toLowerCase();
      return haystack.includes(q);
    });
  }

  function renderPlugins() {
    if (!gridEl) return;
    const visible = getVisiblePlugins();
    updateBatchControls(visible);

    if (visible.length === 0) {
      gridEl.innerHTML = '<div class="empty-state">未找到匹配的 DSH 插件，请尝试更换搜索关键词或切换分类。</div>';
      return;
    }

    const labelMeta = (marketData.metadata && marketData.metadata.labels) || {};
    const catMeta = (marketData.metadata && marketData.metadata.categories) || {};
    gridEl.innerHTML = "";

    visible.forEach((p) => {
      const latest = (p.versions && p.versions[0]) || {};
      const ver = latest.version || "latest";
      const dshRange = latest.engines && latest.engines.dsh ? latest.engines.dsh : "";
      const installCmd = `dsh plugin --profile desktop add ${p.name}`;
      const isSelected = selectedPlugins.has(p.name);

      const card = document.createElement("article");
      card.className = "plugin-card" + (isSelected ? " selected" : "");

      // Header
      const head = document.createElement("div");
      head.className = "plugin-head";

      const titleWrap = document.createElement("div");
      titleWrap.className = "plugin-title-wrap";

      const icon = document.createElement("div");
      icon.className = "plugin-icon";
      icon.textContent = iconGlyph(p.name);

      const titleText = document.createElement("div");
      const h3 = document.createElement("h3");
      h3.className = "plugin-title";
      h3.textContent = loc(p.title, p.name);
      const pkg = document.createElement("div");
      pkg.className = "plugin-pkg";
      pkg.textContent = p.name;
      titleText.appendChild(h3);
      titleText.appendChild(pkg);

      titleWrap.appendChild(icon);
      titleWrap.appendChild(titleText);

      const checkbox = document.createElement("input");
      checkbox.type = "checkbox";
      checkbox.className = "plugin-select";
      checkbox.checked = isSelected;
      checkbox.title = "勾选以批量复制安装命令";
      checkbox.addEventListener("change", () => {
        if (checkbox.checked) selectedPlugins.add(p.name);
        else selectedPlugins.delete(p.name);
        card.classList.toggle("selected", checkbox.checked);
        updateBatchControls(getVisiblePlugins());
      });

      head.appendChild(titleWrap);
      head.appendChild(checkbox);
      card.appendChild(head);

      // Badges
      const badges = document.createElement("div");
      badges.className = "plugin-badges";

      const verChip = document.createElement("span");
      verChip.className = "chip chip-ver";
      verChip.textContent = `v${ver}`;
      badges.appendChild(verChip);

      const pCat = getPluginCategory(p);
      const pLabels = getPluginLabels(p);

      if (pCat && catMeta[pCat]) {
        const catChip = document.createElement("span");
        catChip.className = "chip";
        catChip.textContent = loc(catMeta[pCat].title, pCat);
        badges.appendChild(catChip);
      }

      if (dshRange) {
        const engChip = document.createElement("span");
        engChip.className = "chip";
        engChip.textContent = `DSH ${dshRange}`;
        badges.appendChild(engChip);
      }

      pLabels.forEach((lbl) => {
        const chip = document.createElement("span");
        if (lbl === "check-compat") chip.className = "chip chip-warn";
        else if (lbl === "recommended" || lbl === "intranet-ready") chip.className = "chip chip-ok";
        else chip.className = "chip";
        chip.textContent = labelMeta[lbl] ? loc(labelMeta[lbl].title, lbl) : lbl;
        badges.appendChild(chip);
      });

      card.appendChild(badges);

      // Description
      const desc = document.createElement("p");
      desc.className = "plugin-desc";
      desc.textContent = loc(p.description, "");
      card.appendChild(desc);

      // Intranet note
      if (p.intranetNote) {
        const note = document.createElement("div");
        const isWarn = pLabels.includes("check-compat");
        note.className = "plugin-note" + (isWarn ? " warn" : "");
        note.textContent = p.intranetNote;
        card.appendChild(note);
      }

      // Copy install command
      const cmdBox = document.createElement("div");
      cmdBox.className = "plugin-cmd";
      const codeEl = document.createElement("code");
      codeEl.textContent = installCmd;
      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.textContent = "复制命令";
      copyBtn.addEventListener("click", () => copyText(installCmd, copyBtn));
      cmdBox.appendChild(codeEl);
      cmdBox.appendChild(copyBtn);
      card.appendChild(cmdBox);

      gridEl.appendChild(card);
    });
  }

  if (searchInput) {
    searchInput.addEventListener("input", () => {
      searchQuery = searchInput.value;
      renderPlugins();
    });
  }

  if (copySelectedBtn) {
    copySelectedBtn.addEventListener("click", () => {
      const visible = getVisiblePlugins();
      const targets = selectedPlugins.size > 0 ? Array.from(selectedPlugins) : visible.map((p) => p.name);
      if (targets.length === 0) return;
      const cmd = `dsh plugin --profile desktop add ${targets.join(" ")}`;
      copyText(cmd, copySelectedBtn);
    });
  }

  if (selectAllBtn) {
    selectAllBtn.addEventListener("click", () => {
      getVisiblePlugins().forEach((p) => selectedPlugins.add(p.name));
      renderPlugins();
    });
  }

  if (clearSelectBtn) {
    clearSelectBtn.addEventListener("click", () => {
      selectedPlugins.clear();
      renderPlugins();
    });
  }

  // Load index.json
  fetch("./index.json", { cache: "no-cache" })
    .then((res) => {
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return res.json();
    })
    .then((data) => {
      marketData = data;
      const genEl = document.getElementById("index-updated");
      if (genEl && data.generatedAt) {
        genEl.textContent = `索引更新时间：${data.generatedAt.replace("T", " ").replace("Z", " UTC")}`;
      }
      renderCategories();
      renderPlugins();
    })
    .catch((err) => {
      if (gridEl) {
        gridEl.innerHTML = `<div class="empty-state">加载 <code>index.json</code> 失败：${err.message}</div>`;
      }
    });
})();
