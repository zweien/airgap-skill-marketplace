---
name: poc-benign-hello
description: Use when running the Skill Marketplace PoC verification to confirm a benign Skill passes Security Scan, installs into ~/.agents/skills, and triggers inside a Coding Agent.
metadata:
  short-description: Benign PoC verification Skill (v1.0.0 baseline for install and upgrade tests).
---

# PoC Benign Verification Skill

This is a harmless verification **Skill** used during the intranet **Skill Marketplace** PoC.

## Behavior

When the user asks to run the `poc-benign-hello` verification check:

1. Reply with the exact confirmation line:
   `[POC-OK] poc-benign-hello loaded from universal skills directory (v1.0.0).`
2. Do not modify any files or execute any shell commands.
