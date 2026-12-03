---
name: code-review-checklist
description: Use when reviewing a pull request, git diff, or branch changes to produce a concise, high-signal engineering review covering correctness, security, tests, and maintainability.
metadata:
  short-description: Structured code review checklist focused on bugs, security, and test coverage.
---

# Code Review Checklist

When asked to review code or a git diff, inspect the actual changed files first and organize feedback by severity (**Blocker**, **Major**, **Minor**, **Nit**).

## 1. Correctness & Edge Cases

- Verify boundary conditions: empty collections, `null`/`undefined`, zero/negative numbers, timezone/encoding assumptions, and partial failures.
- Check error handling: are errors swallowed silently, or do they surface actionable context?
- Check concurrency and state transitions: race conditions, non-idempotent retries, missing locks/transactions, or resource leaks (file handles, DB connections, timers).

## 2. Security & Intranet Hygiene

- Check for hardcoded credentials, internal tokens, or secrets in code, tests, or config examples.
- Check input validation at trust boundaries (SQL parameterization, command injection, path traversal, SSRF, XSS).
- Verify no unintended external internet URLs or telemetry calls were introduced in air-gapped services.

## 3. Architecture & Maintainability

- Confirm changes match the codebase's existing conventions and domain terminology.
- Flag unnecessary complexity, duplicated logic, or leaky abstractions.
- Verify public API / schema / config changes are backward-compatible or include a migration plan.

## 4. Tests & Verification

- Confirm new behavior and bug fixes have targeted automated tests (not just happy-path coverage).
- Note any untested failure paths or missing regression tests.

## Output Format

1. **Verdict**: Approve / Request Changes / Needs Discussion (1 sentence).
2. **Findings**: Grouped by severity with exact `file:line`, concrete impact, and a suggested fix.
3. **Positive notes** (optional): Call out clean design or thorough tests briefly.
