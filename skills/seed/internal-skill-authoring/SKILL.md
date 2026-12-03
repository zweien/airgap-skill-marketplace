---
name: internal-skill-authoring
description: Use when creating, reviewing, or publishing a new Agent Skill for the internal Skill Marketplace to ensure it follows SKILL.md conventions and passes Security Scan cleanly.
metadata:
  short-description: Internal guide and checklist for authoring and publishing Agent Skills.
---

# Internal Skill Authoring Guide

Use this Skill whenever you scaffold a new **Skill** or prepare an existing one for publication to our intranet **Skill Marketplace**.

## Directory Structure

Keep each Skill self-contained in its own kebab-case directory:

```text
<skill-slug>/
├── SKILL.md           # Required: YAML frontmatter + clear, actionable instructions
├── scripts/           # Optional: deterministic helper scripts (no hardcoded secrets)
└── references/        # Optional: reference docs or templates loaded on demand
```

## Frontmatter Checklist

1. `name`: lowercase kebab-case slug matching the folder name.
2. `description`: start with "Use when ..." and state exact trigger conditions so **Coding Agents** load it only when relevant.
3. `metadata.short-description`: concise card summary (under 200 characters) shown in **Skill Marketplace** search results.

## Writing Effective Instructions

- State inputs, concrete steps, and expected outputs in imperative bullets.
- Keep `SKILL.md` focused; move long reference tables or examples into `references/` and link to them by relative path.
- Never assume internet access—any script or tool dependency must exist inside our intranet or **Artifact Mirror**.

## Passing Security Scan

Before running `skillhub publish`, verify:

- Zero hardcoded API keys, tokens, passwords, or private keys.
- No instructions attempting to override agent safety rules or conceal actions from the user.
- Any shell commands in `scripts/` avoid unvalidated variable interpolation, `curl | sh`, or outbound requests outside documented intranet endpoints.
- Document why any sensitive command (file deletion, network calls) is required so reviewers can approve medium/low findings quickly.

## Publishing & Versioning

1. Use SemVer (`1.0.0`, `1.0.1`, `1.1.0`) with a short release note explaining what changed.
2. Publish first to your **Team Namespace**:
   ```bash
   skillhub publish ./<skill-slug> --namespace <team-namespace>
   ```
3. Once validated by teammates, request **Promotion** to **Global Scope** via a platform administrator.
