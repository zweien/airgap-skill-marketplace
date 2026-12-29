(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const node = (tag, text = "") => {
    const out = document.createElement(tag);
    out.textContent = text;
    return out;
  };
  const opt = new URLSearchParams(location.search);
  const print = row => (row.kind === "npm" ? "npm" : "Python") + " · " + row.name + "  " + (row.version || "最新版本");
  let token = "", preview = null, busy = false;
  const selected = new Set();

  function message(text, error = false) {
    const box = $("feedback");
    box.textContent = text;
    box.classList.toggle("error", error);
    box.hidden = !text;
    if (text) box.focus();
  }
  function lock() {
    token = "";
    preview = null;
    selected.clear();
    $("workspace").hidden = $("review").hidden = true;
    $("login").hidden = false;
    $("login").reset();
    $("upload").reset();
    for (const id of ["queue","batches","history","contents","plan","metrics"]) $(id).replaceChildren();
  }
  function route() {
    const admin = location.hash === "#admin";
    if (!admin) lock();
    $("new").hidden = admin;
    $("admin").hidden = !admin;
    for (const a of document.querySelectorAll(".switcher a")) {
      if (a.hash === (admin ? "#admin" : "#new")) a.setAttribute("aria-current", "page");
      else a.removeAttribute("aria-current");
    }
    message("");
    window.scrollTo(0,0);
  }
  const secure = location.protocol === "https:" || ["127.0.0.1","localhost","[::1]"].includes(location.hostname);
  $("transport").hidden = secure;
  $("key").disabled = $("login").querySelector("button").disabled = !secure;
  window.addEventListener("hashchange", route);
  window.addEventListener("pagehide", lock);
  route();

  async function api(action, data = {}, checksum) {
    const headers = {};
    if (token) headers.Authorization = "Bearer " + token;
    if (checksum) headers["X-Checksum"] = checksum;
    else headers["Content-Type"] = "application/json";
    const response = await fetch("./updates/" + action, {
      method:"POST", credentials:"omit", headers, body:checksum ? data : JSON.stringify(data)
    });
    if (response.status === 401) lock();
    if (response.status === 429) throw Error("申请频率过高，请稍后再试。");
    if (response.status === 413) throw Error("文件超过上传限制，请分批导出。");
    const result = await response.json().catch(() => null);
    if (!response.ok || !result) throw Error(result?.error || "服务暂时不可用，请检查更新服务后重试。");
    return result;
  }
  function action(id, fn) {
    const control = $(id);
    const form = control.tagName === "FORM";
    const b = form ? control.querySelector("button") : control;
    control.addEventListener(form ? "submit" : "click", async e => {
      e.preventDefault();
      if (busy) return;
      busy = true;
      message("");
      const label = b.textContent;
      b.disabled = true;
      b.textContent = "处理中…";
      try { await fn(); }
      catch (err) { message(err.message, true); }
      finally {
        b.textContent = label;
        b.disabled = busy = false;
        count();
      }
    });
  }
  const form = $("request");
  function example() {
    $("package").placeholder = form.elements.kind.value === "npm" ? "例如 @scope/package" : "例如 openpyxl";
  }
  form.elements.kind.value = opt.get("kind") === "python" ? "python" : "npm";
  $("package").value = (opt.get("name") || "").slice(0,214);
  form.onchange = example;
  example();
  action("request", async () => {
    const result = await api("request", {
      kind:form.elements.kind.value, name:$("package").value, version:$("version").value, reason:$("reason").value
    });
    message("申请 #" + result.id + (result.merged ? " 已合并到相同需求。" : " 已提交，等待管理员处理。"));
    form.reset();
    example();
    history.replaceState(null, "", location.pathname);
  });
  function count() {
    $("export").disabled = busy || !selected.size;
    $("export").textContent = "导出清单" + (selected.size ? " (" + selected.size + ")" : "");
  }
  function download(manifest) {
    const link = node("a");
    link.download = "idrl-requests-" + manifest.batch + ".json";
    link.href = URL.createObjectURL(new Blob([JSON.stringify(manifest, null, 2)], {type:"application/json"}));
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 5000);
  }
  function record(parent, title, sub, label, handler) {
    const line = node("div"), body = node("div");
    line.className = "record";
    body.append(title, node("p", sub));
    line.append(body);
    if (label) {
      const btn = node("button", label);
      btn.className = "text-btn";
      btn.onclick = async () => {
        if (busy) return;
        btn.disabled = true;
        try { await handler(); } catch (err) { message(err.message, true); }
        finally { btn.disabled = false; }
      };
      line.append(btn);
    }
    $(parent).append(line);
    return line;
  }
  async function load() {
    const current = token;
    const data = await api("list");
    if (token !== current || !token) return;
    $("workspace").hidden = false;
    $("login").hidden = true;
    const pending = data.requests.filter(r => r.status === "pending");
    const batches = new Map();
    for (const r of data.requests.filter(r => r.status === "exported")) {
      if (!batches.has(r.batch)) batches.set(r.batch, []);
      batches.get(r.batch).push(print(r));
    }
    const date = t => new Date(t * 1000).toLocaleString("zh-CN", {hour12:false});
    $("metrics").textContent = pending.length + " 项待处理 · " + batches.size + " 批等待回传";
    for (const id of ["queue","batches","history"]) $(id).replaceChildren();
    selected.clear();
    for (const row of pending) {
      const title = node("label"), check = node("input");
      check.type = "checkbox";
      check.onchange = () => {
        if (check.checked) selected.add(row.id); else selected.delete(row.id);
        count();
      };
      title.append(check, print(row));
      record("queue", title, ["#" + row.id, date(row.created), row.votes + " 次申请", row.reason].filter(Boolean).join(" · "),
        "退回", async () => {
          if (!confirm("确认退回申请 #" + row.id + "？")) return;
          await api("reject", {id:row.id});
          await load();
        });
    }
    $("select-all").disabled = !pending.length;
    $("select-all").onclick = () => {
      const boxes = [...$("queue").querySelectorAll("input")];
      const value = !boxes.every(box => box.checked);
      boxes.forEach(box => { box.checked = value; box.onchange(); });
    };
    for (const [batch, items] of batches) {
      const line = record("batches", node("strong", batch), items.join("，"), "重新下载", async () => download(await api("download", {batch})));
      const cancel = node("button", "撤回");
      cancel.className = "text-btn";
      cancel.onclick = async () => {
        if (busy || !confirm("撤回后原清单和回传包失效，所有申请回到待处理列表。确认撤回？")) return;
        try {
          await api("withdraw", {batch});
          $("upload").onchange();
          await load();
          message("已撤回批次，可重新勾选和导出。");
        } catch (err) { message(err.message, true); }
      };
      line.append(cancel);
    }
    for (const ev of data.history) {
      record("history", node("strong", ev.action + " · " + ev.message), [date(ev.created), ev.batch, ev.checksum].filter(Boolean).join(" · "));
    }
    for (const id of ["queue","batches","history"]) if (!$(id).childElementCount) {
      $(id).append(node("p", {queue:"暂无待处理申请", batches:"暂无待回传批次", history:"暂无操作记录"}[id]));
    }
    count();
  }
  action("login", async () => {
    if (!secure) return;
    token = $("key").value.trim();
    $("key").value = "";
    await load();
  });
  $("logout").onclick = () => { lock(); message(""); };
  action("reload", load);
  action("export", async () => {
    const batch = await api("export", {ids:[...selected]});
    download(batch);
    await load();
    message("已导出 " + batch.items.length + " 项。可在「等待回传」重新下载清单。");
  });
  $("upload").onchange = () => { preview = null; $("review").hidden = true; };
  action("upload", async () => {
    preview = null;
    $("review").hidden = true;
    const hash = $("hash").files[0], file = $("archive").files[0];
    if (hash.size > 2048 || file.size > 2147483648) throw Error("校验文件或压缩包过大。");
    const checksum = (await hash.text()).trim().split(/\s+/)[0].toLowerCase();
    if (!/^[a-f0-9]{64}$/.test(checksum)) throw Error("校验文件应包含 64 位 SHA-256 值。");
    preview = await api("inspect", file, checksum);
    $("plan").textContent = "批次 " + preview.batch + " 校验通过。共 " + preview.total + " 个文件，新增 " +
      preview.added + " 个，已有 " + (preview.total - preview.added) + " 个。";
    $("contents").textContent = preview.packages.join("\n");
    $("review").hidden = false;
    $("apply").focus();
  });
  action("apply", async () => {
    if (!preview) return;
    const result = await api("apply", {checksum:preview.checksum});
    $("upload").reset();
    $("upload").onchange();
    await load();
    message("已导入 " + result.batch + "，新增 " + result.added + " 个文件。下一轮扫描后可在资源目录查询。");
  });
})();
