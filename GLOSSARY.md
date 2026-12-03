# Air-Gapped Agent Skill Marketplace

An air-gapped internal marketplace for publishing, auditing, discovering, and installing reusable Agent Skills for engineering teams.

## Language

**Skill**:
A self-contained, versioned capability package centered on a `SKILL.md` file (with optional helper scripts and reference files) that a **Coding Agent** loads on demand.
_Avoid_: Plugin, tool, prompt template

**Skill Marketplace**:
The internal registry where team members publish, govern, discover, and download **Skills** within the intranet.
_Avoid_: Skill store, plugin repo

**Coding Agent**:
An AI-assisted development client that discovers and executes installed **Skills** from local project or user directories.
_Avoid_: AI IDE, bot, assistant

**Security Scan**:
An automated pre-publication audit of a **Skill** that combines static rules with an internal LLM to detect prompt injection, dangerous commands, or credential leaks.
_Avoid_: Lint, static check

**Team Namespace**:
A shared organizational scope in the **Skill Marketplace** where members publish and iterate on **Skills** under lightweight governance.
_Avoid_: Group, repo, workspace

**Global Scope**:
The curated, organization-wide catalog of vetted **Skills** elevated via **Promotion** from a **Team Namespace**.
_Avoid_: Public store, root namespace

**Promotion**:
The administrative action of elevating a vetted **Skill** version from a **Team Namespace** into the **Global Scope**.
_Avoid_: Release, sync, copy

**Offline Bundle**:
A self-contained transfer artifact used to deploy the **Skill Marketplace** or update an **Artifact Mirror** across the air gap without internet access.
_Avoid_: Mirror, backup

**Artifact Mirror**:
A paired external-staging and intranet package registry used to harvest required dependencies online and import them into the air-gapped network.
_Avoid_: Cache server, proxy, CDN
