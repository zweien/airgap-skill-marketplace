(() => {
  const root = document.documentElement;
  let theme;
  try { theme = localStorage.getItem("portal-theme"); } catch {}
  root.dataset.theme = theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
  document.addEventListener("DOMContentLoaded", () => {
    const title = window.PORTAL_CONFIG?.siteTitle;
    if (title && title !== "内网研发镜像站 & Skill 市场") document.getElementById("nav-title").textContent = title;
    const toggle = document.getElementById("theme-toggle");
    function paint() {
      const dark = root.dataset.theme === "dark";
      toggle.title = dark ? "切换浅色模式" : "切换深色模式";
      toggle.setAttribute("aria-label", toggle.title);
      toggle.innerHTML = '<svg width="19" height="19" viewBox="0 0 24 24" aria-hidden="true">' +
        (dark ? '<circle cx="12" cy="12" r="4"/><path d="M12 1v3m0 16v3M1 12h3m16 0h3M4 4l2 2m12 12 2 2M4 20l2-2M18 6l2-2"/>' :
          '<path d="M20.5 14A9 9 0 0 1 10 3.5 9 9 0 1 0 20.5 14Z"/>') + '</svg>';
    }
    paint();
    toggle.onclick = () => {
      root.dataset.theme = root.dataset.theme === "dark" ? "light" : "dark";
      try { localStorage.setItem("portal-theme", root.dataset.theme); } catch {}
      paint();
    };
  });
})();

// Keep the configured intranet origin and reverse-proxy prefix, including scoped npm names.
function originalLink(label, base, path, name) {
  const link = document.createElement("a");
  const coordinate = name.split("/").map(part => encodeURIComponent(part).replace(/^%40/, "@")).join("/");
  link.href = base.replace(/\/+$/, "") + path + coordinate;
  link.target = "_blank";
  link.rel = "noopener noreferrer";
  link.textContent = label + " ↗";
  link.title = "在新标签页打开" + label;
  return link;
}

async function copyText(value, button) {
  const original = button.innerHTML;
  if (button.disabled) return;
  button.disabled = true;
  let copied = false;
  try {
    await navigator.clipboard.writeText(value);
    copied = true;
  } catch {
    const field = document.createElement("textarea");
    field.value = value;
    field.style.cssText = "position: fixed; opacity: 0";
    (document.querySelector("dialog[open]") || document.body).append(field);
    field.select();
    try { copied = document.execCommand("copy"); } catch {}
    field.remove();
  }
  button.textContent = copied ? "已复制" : "复制失败";
  setTimeout(() => {
    button.innerHTML = original;
    button.disabled = false;
  }, 1400);
}
