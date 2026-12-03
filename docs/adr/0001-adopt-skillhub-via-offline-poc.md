# Adopt iflytek/skillhub via an offline PoC instead of building on Gitea

We will adopt `iflytek/skillhub` (Apache 2.0) as the core intranet **Skill Marketplace**, starting with a time-boxed offline PoC before committing to production rollout. Although the intranet already runs Gitea, `iflytek/skillhub` gives us enterprise OIDC/SCIM authentication (matching our existing Authentik SSO), team namespaces, audit logs, and a built-in OpenAI-compatible LLM **Security Scan** out of the box—saving months of custom build while leaving a clean exit path if air-gapped blockers emerge during the PoC.

## Considered Options

- **Gitea-backed custom Web marketplace + CLI**: Reuses Gitea as the single source of truth for versioning and PR review, with a lightweight custom UI/CLI in a stack we control. Rejected for Phase 1 because we would have to build auth integration, search/discovery, packaging, and LLM security scanning from scratch.
- **Pure Git repo + CLI (no Web UI)**: Lowest operational cost, but poor discoverability and no central governance, audit trail, or automated pre-publish security scanning.

## Consequences

- Operations must manage a multi-container offline bundle (SkillHub server/web/scanner, PostgreSQL, Redis, and storage) and pin explicit release tags since upstream is still in `v0.2.x`.
- Deep backend customization requires Java 21 / Spring Boot; Phase 1 should stay strictly within configuration and peripheral tooling (CLI packaging, agent adapters, offline deployment scripts).
- If the offline PoC reveals unacceptable air-gap blockers (e.g., hard external runtime dependencies or Authentik OIDC incompatibility), we fall back to the Gitea-backed custom build.
