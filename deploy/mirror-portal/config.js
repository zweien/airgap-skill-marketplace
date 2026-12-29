// =============================================================================
// Intranet Portal Runtime Configuration
// Leave any URL empty ("") to auto-detect from the browser's current hostname
// and the default 1xxxx ports (SkillHub :18088, Verdaccio :14873, PyPI :18081).
//
// If your intranet uses HTTPS reverse-proxy domains, fill them in below and
// refresh the browser (no container restart required):
// =============================================================================
window.PORTAL_CONFIG = {
  siteTitle: "内网研发镜像站",
  // Use kind:name, including namespace for skills and suites. Missing items are skipped.
  featured: ["skill:global/ppt-master", "npm:playwright", "python:openpyxl", "python:python-docx", "npm:@astron-team/skillhub"],
  orgNotice: "本站点仅供内网研发环境使用，所有包与 Skill 均经离线同步与校验。如需补充新包或新 Skill，请联系平台管理员。",
  skillhubUrl: "",      // e.g. "https://skillhub.internal.example.com"
  npmRegistryUrl: "",   // e.g. "https://npm.internal.example.com"
  pypiIndexUrl: "",     // e.g. "https://pypi.internal.example.com/simple/"
  skillhubPort: 18088,
  npmPort: 14873,
  pypiPort: 18081,
  pythonVersions: "3.12 / 3.13",
  nodeVersion: "18+ / 24 LTS",
  adminContact: "平台管理员"
};
