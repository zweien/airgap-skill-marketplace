(() => {
  "use strict";
  const { cfg, urls, trustedFlag } = window.portal;
  const $ = id => document.getElementById(id);
  const labels = { all: "全部", npm: "npm", python: "Python", skill: "Skill", suite: "Skill 套件", dsh: "DSH 插件" };
  const featured = cfg.featured || ["skill:global/ppt-master", "npm:playwright", "python:openpyxl", "python:python-docx", "npm:@astron-team/skillhub"];
  const query = $("query"), drawer = $("drawer"), detail = $("detail");
  const limit = 15;
  let rows = [], category = "all", page = 1, loading = false, failures = [], request = 0;
  let opener;
  let installer = "pip";
  const key = r => r.kind + ":" + r.name;
  const isSkill = r => ["skill", "suite"].includes(r.kind);
  const dateFormat = new Intl.DateTimeFormat("sv-SE");
  const fmt = s => dateFormat.format(new Date(s * 1000));
  const normalize = s => String(s).toLowerCase().replace(/[._-]+/g, "-");
  function el(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text != null) node.textContent = text;
    return node;
  }
  function button(text, cls, fn) {
    const b = el("button", cls, text);
    b.type = "button";
    b.onclick = fn;
    return b;
  }
  function command(r, v) {
    switch (r.kind) {
      case "npm": return 'npm install ' + r.name + '@' + v + ' --registry "' + urls.npm + '"';
      case "python": return installer === "uv"
        ? 'uv pip install ' + r.name + '==' + v + ' --default-index "' + urls.pypi + '" --no-python-downloads'
        : 'python -m pip install ' + r.name + '==' + v + ' -i "' + urls.pypi + '"' + trustedFlag;
      case "dsh": return "dsh plugin --profile desktop add " + r.name + "@" + v;
      case "suite": return "skillhub suite install @" + r.name + " --version " + v + " --dir ~/.agents/skills";
      case "skill": return "skillhub install " + r.name + " --version " + v + " --dir ~/.agents/skills";
    }
  }
  async function read(path) {
    const res = await fetch("./catalog/" + path, { cache: "no-store", signal: AbortSignal.timeout(22000) });
    if (!res.ok) throw new Error(String(res.status));
    return res.json();
  }
  function badge(r) {
    return el("span", "kind " + r.kind, labels[r.kind]);
  }
  function score(r, text) {
    if (!text) return 1;
    const terms = [r.name, r.title, r.name.split("/").pop()].map(normalize);
    if (terms.includes(text)) return 6;
    if (terms.some(t => t.startsWith(text))) return 5;
    if (terms.some(t => t.includes(text))) return 4;
    const body = normalize([r.name, r.title, r.summary, r.keywords, r.note].join(" "));
    if (text.split(/\s+/).every(word => body.includes(word))) return 3;
    // Ordered subsequence match for abbreviated names such as "plywrt".
    return text.length >= 3 && terms.some(t => {
      let i = 0;
      for (const c of t) if (c === text[i]) i++;
      return i === text.length;
    }) ? 1 : 0;
  }
  function showItem(r, trigger) {
    if (!drawer.open) opener = trigger;
    location.hash = "item=" + encodeURIComponent(key(r));
  }
  const amount = r => r.kind === "suite" ? r.installs : r.downloads;
  const metric = kind => kind === "suite" ? "套件安装" : kind === "dsh" ? "关联 npm 包下载" : "下载";
  const number = n => n.toLocaleString("zh-CN");
  function counter(r) {
    const value = amount(r);
    const caption = metric(r.kind);
    const count = el("span", "download-count", value == null ? "暂无统计" :
      (r.kind === "suite" ? "安装 " : r.kind === "dsh" ? "npm 下载 " : "") + number(value));
    count.title = "累计" + caption + (value == null ? "暂无统计" : " " + number(value) + " 次");
    return count;
  }
  // Build the ranking independently of the version of the offline installation guide.
  const board = el("section", "results leaderboard");
  board.setAttribute("aria-label", "下载排行");
  const head = el("div", "results-head");
  const heading = el("h2", "", "下载排行");
  const tabs = el("div", "rank-tabs");
  const leaders = el("div", "rank-list");
  const legend = el("div", "rank-note");
  const nav = el("div", "rank-nav");
  let rankKind = "skill", expanded = false, rankPage = 0;
  const expand = button("完整榜单 →", "text-btn", () => {
    expanded = !expanded;
    rankPage = 0;
    renderRanks();
  });
  for (const kind of ["skill", "suite", "dsh", "npm", "python"]) {
    const tab = button(labels[kind], "", () => {
      rankKind = kind;
      rankPage = 0;
      renderRanks();
    });
    tab.dataset.rank = kind;
    tabs.append(tab);
  }
  head.append(heading, tabs, expand);
  board.append(head, leaders, legend, nav);
  document.querySelector(".finder").after(board);
  document.querySelector(".columns span:nth-child(4)").after(el("span", "", "累计次数"));
  function renderRanks() {
    board.hidden = !!query.value.trim() || category !== "all";
    if (board.hidden) return;
    for (const b of tabs.children) b.setAttribute("aria-pressed", b.dataset.rank === rankKind);
    const group = rows.filter(r => r.kind === rankKind);
    const ranked = group.filter(r => amount(r) > 0)
      .sort((a, b) => amount(b) - amount(a) || a.name.localeCompare(b.name));
    const pages = Math.ceil(ranked.length / 20);
    rankPage = Math.max(0, Math.min(rankPage, pages - 1));
    const start = expanded ? rankPage * 20 : 0;
    heading.textContent = expanded ? "完整榜单" : "下载排行";
    expand.textContent = expanded ? "返回前 10 名" : "完整榜单 →";
    expand.setAttribute("aria-expanded", expanded);
    leaders.replaceChildren();
    nav.replaceChildren();
    const visible = ranked.slice(start, start + (expanded ? 20 : 10));
    leaders.style.setProperty("--rank-rows", Math.ceil(visible.length / 2));
    for (const [i, r] of visible.entries()) {
      const rank = start + i + 1;
      const entry = button("", "rank-entry", e => showItem(r, e.currentTarget));
      entry.title = r.name;
      entry.append(el("span", "position", String(rank).padStart(2, "0")),
        el("span", "rank-title", r.title), el("strong", "", number(amount(r))));
      leaders.append(entry);
    }
    const source = rankKind === "suite" || rankKind === "skill" ? "SkillHub" : "本站启用统计以来";
    legend.textContent = source + " · 累计" + metric(rankKind) + "次数" +
      (source === "SkillHub" ? "" : "，含间接依赖") +
      (ranked.length ? " · " + (expanded ? "共 " + ranked.length + " 项" : "前 10 名") : "");
    if (!visible.length) {
      legend.textContent += "　" + (loading ? "正在读取…" :
        group.some(r => amount(r) != null) ? "尚无" + metric(rankKind) + "记录" : "暂无统计");
    }
    if (expanded && pages > 1) {
      function turn(delta) {
        rankPage += delta;
        renderRanks();
        board.scrollIntoView({block:"start"});
      }
      const prev = button("上一页", "text-btn", () => turn(-1));
      const next = button("下一页", "text-btn", () => turn(1));
      prev.disabled = rankPage === 0;
      next.disabled = rankPage + 1 === pages;
      nav.append(prev, el("span", "", (rankPage + 1) + " / " + pages), next);
    }
  }
  function listRow(r) {
    const row = el("div", "row entry");
    const name = button("", "entry-name", e => showItem(r, e.currentTarget));
    name.append(el("strong", "", r.title));
    const sub = [r.name !== r.title && r.name, r.summary].filter(Boolean).join(" · ");
    if (sub) name.append(el("span", "summary", sub));
    const version = r.versions[0].version;
    const actions = el("div", "actions");
    const copy = button("复制命令", "copy-mini", async e => {
      const b = e.currentTarget;
      if (isSkill(r)) {
        try {
          const fresh = await read("detail?" + new URLSearchParams({kind:r.kind, name:r.name}));
          if (!fresh.versions.some(v => v.version === version)) throw new Error();
        } catch {
          b.textContent = "请刷新";
          return;
        }
      }
      copyText(command(r, version), b);
    });
    copy.setAttribute("aria-label", "复制 " + labels[r.kind] + " " + r.name + " 安装命令");
    actions.append(button("详情", "text-btn", e => showItem(r, e.currentTarget)), copy);
    row.append(name, badge(r), el("span", "ver", version), el("time", "", fmt(r.updated)), counter(r), actions);
    return row;
  }
  const filters = Object.keys(labels).filter(k => k !== "suite");
  for (const k of filters) {
    const b = button(labels[k], "filter", () => {
      page = 1;
      category = k;
      render();
    });
    b.dataset.kind = k;
    b.append(el("span"));
    $("types").append(b);
  }
  function render() {
    renderRanks();
    const text = normalize(query.value.trim());
    const matches = rows.map(r => ({r, score: score(r, text)})).filter(m => m.score);
    const plugins = new Set(matches.filter(m => m.r.kind === "dsh").map(m => m.r.name));
    function belongs(r, type) {
      if (type === "all") return r.kind !== "npm" || !plugins.has(r.name);
      return type === "skill" ? isSkill(r) : type === r.kind;
    }
    for (const b of $("types").children) {
      const type = b.dataset.kind;
      b.setAttribute("aria-pressed", type === category);
      b.firstElementChild.textContent = loading ? "…" : matches.filter(m => belongs(m.r, type)).length;
    }
    const results = matches.filter(m => belongs(m.r, category))
      .sort((a,b) => b.score - a.score || b.r.updated - a.r.updated || a.r.name.localeCompare(b.r.name));
    const pages = Math.max(1, Math.ceil(results.length / limit));
    page = Math.min(page, pages);
    $("featured").replaceChildren(el("span", "", "常用资源"));
    for (const id of featured) {
      const r = rows.find(r => key(r) === id);
      if (r) $("featured").append(button(r.name.split("/").pop(), "", e => showItem(r, e.currentTarget)));
    }
    $("featured").hidden = $("featured").children.length === 1;
    $("alerts").hidden = !failures.length;
    $("alerts").textContent = failures.join("、") + " 暂时无法查询，请稍后刷新。";
    $("caption").textContent = text ? "搜索结果" : "最近更新";
    $("total").textContent = loading ? "正在加载…" : "共 " + results.length + " 项";
    $("items").replaceChildren(...results.slice((page-1)*limit, page*limit).map(({r}) => listRow(r)));
    if (!results.length) {
      const empty = el("div", "empty", loading ? "正在查询内网资源…" : failures.length ?
        "暂未找到结果，部分来源不可用。" : "未找到匹配的资源，试试其他关键词或类型。");
      if (!loading && ["all", "npm", "python"].includes(category)) {
        const apply = el("a", "btn btn-primary", "申请补充依赖");
        apply.href = "./requests.html?" + new URLSearchParams({name: query.value.trim(), kind: category});
        apply.style.cssText = "display:flex;width:fit-content;margin:16px auto";
        empty.append(apply);
      }
      if (text || category !== "all") empty.append(button("清除筛选", "text-btn", () => {
        query.value = ""; category = "all"; page = 1; render(); query.focus();
      }));
      $("items").append(empty);
    }
    $("pager").replaceChildren();
    if (pages > 1) {
      function turn(delta) {
        page += delta;
        render();
        $("types").scrollIntoView({block: "start"});
      }
      const prev = button("上一页", "copy-mini", () => turn(-1));
      const next = button("下一页", "copy-mini", () => turn(1));
      prev.disabled = page === 1;
      next.disabled = page === pages;
      $("pager").append(prev, el("span", "", page + " / " + pages), next);
    }
  }

  function section(title, value) {
    if (value) detail.append(el("h3", "", title), el("p", "", value));
  }
  function sourceLink(r) {
    switch (r.kind) {
      case "skill": return originalLink("SkillHub 技能详情", urls.skillhub, "/space/", r.name);
      case "suite": return originalLink("SkillHub 套件详情", urls.skillhub, "/suite/", r.name);
      case "python": return originalLink("PyPI 文件列表", urls.pypi, "/", r.name + "/");
      case "npm":
      case "dsh": return originalLink("npm 包详情", urls.npm, "/-/web/detail/", r.name);
    }
  }
  async function pythonDescription(container, name, version) {
    try {
      const { text } = await read("description?" + new URLSearchParams({ name, version }));
      if (text && container.isConnected) {
        container.append(el("summary", "", "项目说明 · " + version), el("pre", "", text));
        container.hidden = false;
      }
    } catch { /* Optional metadata should not block installation or the original index link. */ }
  }
  function paintDetail(r, version) {
    const v = r.versions.find(d => d.version === version) || r.versions[0];
    const selected = v.version;
    const title = el("h2", "", r.title);
    title.id = "detail-name";
    const select = el("select");
    select.setAttribute("aria-label", "安装版本");
    for (const d of r.versions) select.add(new Option(d.version, d.version));
    select.value = selected;
    select.onchange = () => {
      history.replaceState(null, "", "#item=" + encodeURIComponent(key(r)) + "&version=" + encodeURIComponent(select.value));
      if (r.kind === "suite") openDetail(key(r), select.value);
      else { paintDetail(r, select.value); detail.querySelector("select").focus(); }
    };
    const versions = el("label", "choose", "安装版本");
    versions.append(select);
    const code = el("code", "install", command(r, selected));
    const action = r.kind === "dsh" ? "安装到 DSH" : r.kind === "npm" ? "添加到 npm 项目" :
      r.kind === "suite" ? "整套安装" : "安装命令";
    const source = el("div", "detail-source");
    source.append(badge(r), sourceLink(r));
    detail.replaceChildren(source, title);
    const total = amount(r);
    const stats = el("div", "detail-count", total == null ? "暂无统计" :
      "累计" + metric(r.kind) + " " + number(total) + " 次" +
      (v.downloads == null ? "" : "　·　当前版本 " + number(v.downloads) + " 次"));
    detail.append(stats);
    if (r.name !== r.title) detail.append(el("code", "", r.name));
    if (v.summary || r.summary) detail.append(el("p", "", v.summary || r.summary));
    if (r.kind === "python") {
      const docs = el("details", "package-docs");
      docs.hidden = true;
      detail.append(docs);
      pythonDescription(docs, r.name, selected);
    }
    detail.append(versions);
    if (r.kind === "python") {
      const tools = el("div", "installer");
      tools.setAttribute("role", "group");
      tools.setAttribute("aria-label", "Python 安装工具");
      const hint = el("p", "", "请先激活虚拟环境，或用 uv venv 创建项目环境。");
      const update = () => {
        for (const tool of tools.children) tool.setAttribute("aria-pressed", tool.textContent === installer);
        hint.hidden = installer !== "uv";
        code.textContent = command(r, selected);
      };
      for (const name of ["pip", "uv"]) tools.append(button(name, "filter", () => {
        installer = name;
        update();
      }));
      update();
      detail.append(tools, hint);
    }
    detail.append(el("h3", "", action), code,
      button("复制安装命令", "btn btn-primary", e => copyText(code.textContent, e.currentTarget)));
    const guide = r.kind === "dsh" ? originalLink("DSH 插件市场", "./dsh-market", "/#plugin=", r.name)
      : el("a", "", "查看接入指南 →");
    guide.className = "guide-link";
    if (r.kind !== "dsh") guide.href = r.kind === "python" ? "#manual" : "#onboarding";
    if (r.kind === "python") guide.onclick = () => $(`manual-${installer}`).parentElement
      .querySelector(`[data-tab="manual-${installer}"]`).click();
    detail.append(guide);
    section("使用说明", r.note || v.note);
    section("运行要求", v.runtime && ({npm:"Node.js", python:"Python", dsh:"DSH"}[r.kind] + " " + v.runtime));
    section("可用分发包", v.platforms?.join(" · "));
    section("依赖", v.dependencies?.join("、"));
    if (r.members?.length) {
      detail.append(el("h3", "", "公开成员 · " + r.members.length));
      for (const name of r.members) {
        const item = rows.find(i => i.kind === "skill" && i.name === name);
        if (item) detail.append(button(name, "member", () => showItem(item)));
      }
    }
    if (r.kind === "dsh" || r.kind === "npm") {
      const other = rows.find(i => i.name === r.name && i.kind === (r.kind === "dsh" ? "npm" : "dsh"));
      if (other) detail.append(button("查看关联的 " + labels[other.kind] + " 资源 →", "member", () => showItem(other)));
    }
  }
  async function openDetail(id, version) {
    const ticket = ++request;
    if (!drawer.open) drawer.showModal();
    drawer.scrollTop = 0;
    detail.textContent = "正在查询资源…";
    $("share").disabled = true;
    const row = rows.find(r => key(r) === id);
    if (!row) {
      detail.textContent = "资源不可用或未公开。";
      return;
    }
    try {
      const r = isSkill(row) ? await read("detail?" + new URLSearchParams({
        kind:row.kind, name:row.name, version:version || ""
      })) : row;
      if (ticket !== request) return;
      if (r.kind === "suite") r.installs = row.installs;
      if (version && !r.versions.some(v => v.version === version)) {
        detail.textContent = "该版本已不可用，请返回目录重新选择。";
        return;
      }
      paintDetail(r, version);
      $("share").disabled = false;
    } catch {
      if (ticket === request) detail.textContent = "资源暂时无法访问，请刷新目录后重试。";
    }
  }
  function close() {
    if (location.hash.startsWith("#item=")) history.replaceState(null, "", location.pathname + location.search);
    request++;
    detail.replaceChildren();
    drawer.close();
    opener?.focus();
    opener = null;
  }
  function route() {
    const hash = location.hash.slice(1);
    const id = new URLSearchParams(hash).get("item");
    const guide = ["mirrors","onboarding","manual","skills-cli","faq"].includes(hash);
    const view = guide ? "guide" : hash === "runtimes" ? hash : "catalog";
    for (const node of document.querySelectorAll("[data-view]")) {
      if (node.dataset.view === view) node.setAttribute("aria-current", "page");
      else node.removeAttribute("aria-current");
    }
    $("directory").hidden = view !== "catalog";
    $("guide-links").hidden = !guide;
    $("org-notice").hidden = !guide;
    for (const s of document.querySelectorAll("main > .section")) s.hidden = hash !== s.id;
    if (id && !loading) openDetail(id, new URLSearchParams(hash).get("version"));
    if (!id && drawer.open) close();
    if (view !== "catalog") requestAnimationFrame(() => window.scrollTo(0, 0));
  }
  let timer;
  async function refresh(quiet = false) {
    clearTimeout(timer);
    if (loading) return;
    loading = true;
    $("refresh").disabled = true;
    if (!quiet) render();
    const next = [], errors = [];
    await Promise.all(["packages", "skill", "suite"].map(async source => {
      try {
        const result = await read(source);
        next.push(...result.items);
        for (const error of result.errors || []) errors.push(labels[error]);
      } catch {
        errors.push(labels[source] || "npm、Python、DSH 插件");
      }
    }));
    const changed = JSON.stringify(next.sort((a,b) => key(a).localeCompare(key(b)))) !== JSON.stringify(rows)
      || errors.join() !== failures.join();
    rows = next;
    failures = errors;
    loading = false;
    $("refresh").disabled = false;
    if (quiet && !changed) {
      if (!drawer.open && location.hash.startsWith("#item=")) route();
      return;
    }
    render();
    route();
  }
  $("close").onclick = close;
  drawer.oncancel = e => { e.preventDefault(); close(); };
  drawer.onclick = e => { if (e.target === drawer && e.clientX < drawer.getBoundingClientRect().left) close(); };
  $("share").onclick = e => copyText(location.href, e.currentTarget);
  $("refresh").onclick = () => refresh();
  $("search-form").onsubmit = e => { e.preventDefault(); page = 1; refresh(); };
  query.oninput = () => {
    page = 1;
    render();
    clearTimeout(timer);
    timer = setTimeout(() => { if (!drawer.open) refresh(true); }, 600);
  };
  window.addEventListener("hashchange", route);
  document.addEventListener("keydown", e => {
    if (e.key === "/" && e.target !== query && !drawer.open && !$("directory").hidden) {
      e.preventDefault(); query.focus();
    }
  });
  window.addEventListener("pageshow", e => { if (e.persisted) refresh(); });
  refresh();
  route();
})();
