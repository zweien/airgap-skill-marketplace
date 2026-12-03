---
name: git-commit-conventions
description: Use when crafting git commit messages, squashing commits, or drafting pull request descriptions from staged or branch diffs.
metadata:
  short-description: Drafts Conventional Commit messages and concise PR summaries from git diffs.
---

# Git Commit Conventions & PR Summary

When asked to write a commit message or PR description, inspect `git diff --staged` (for commits) or `git diff <base>...HEAD` (for PRs) before writing.

## Commit Message Format (Conventional Commits)

```text
<type>(<optional-scope>): <imperative lowercase summary <= 72 chars>

<optional body explaining WHY the change was made, not just WHAT changed>

<optional footer: BREAKING CHANGE: ... or Refs: #123>
```

Allowed `<type>` values:
- `feat`: new user-facing capability
- `fix`: bug fix
- `refactor`: behavior-preserving code restructuring
- `docs`: documentation only
- `chore`: build, CI, dependency, or tooling maintenance
- `test`: adding or updating tests
- `perf`: measurable performance improvement

## Rules

- Keep the subject line imperative ("add", "fix", "remove" — not "added" or "fixes") with no trailing period.
- If a diff mixes unrelated concerns, recommend splitting into separate atomic commits.
- Never fabricate ticket IDs, test results, or metrics not observed in the diff/session.

## Pull Request Summary Template

```markdown
## Summary
- 1–3 concise bullets covering the motivation and key changes.

## Verification
- Exact commands run and observed results (or remaining manual checks).

## Risks / Rollback
- Call out config changes, migrations, or breaking behavior if any.
```
