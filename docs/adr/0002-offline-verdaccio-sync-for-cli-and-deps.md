# Use a paired offline Verdaccio mirror for CLI and npm dependency sync

We will deploy a lightweight air-gapped Verdaccio container (with external uplinks disabled) as our intranet **Artifact Mirror** for npm packages, paired with an online staging workflow that harvests required packages and their transitive dependencies into an **Offline Bundle** for import into the intranet. This lets developers install `@astron-team/skillhub` via standard `npm install -g` without an internet connection, and establishes a repeatable channel for bringing in future Coding Agent CLIs, MCP servers, or Skill script dependencies on demand.

## Considered Options

- **Cross-platform standalone binaries (`bun build --compile`) hosted on Gitea Releases**: Requires zero extra containers and no local Node.js runtime, but demands per-OS builds, risks native-module incompatibilities, and does not help with other npm-based agent tools or Skill dependencies.
- **Gitea built-in npm Package Registry**: Zero extra containers since Gitea is already deployed, but importing third-party packages with deep transitive dependency trees requires publishing each package individually rather than syncing a pre-warmed registry storage directory.

## Consequences

- Developer machines must have Node.js/npm installed and pointed at the intranet Verdaccio URL (configured via our client setup script).
- Operators maintain an online staging Verdaccio instance (or export script) to harvest new packages and merge updated tarballs and package metadata into the intranet storage volume.
