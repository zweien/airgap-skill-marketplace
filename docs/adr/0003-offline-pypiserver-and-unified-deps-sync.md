# Add offline pypiserver and unify npm + PyPI dependency sync

We will pair a lightweight air-gapped `pypiserver/pypiserver:v2.3.2` container (`--disable-fallback`, read-only `/data/packages`) alongside Verdaccio, harvest binary wheels across Windows (`win_amd64`) and Linux (`manylinux2014_x86_64`) for Python 3.11 and 3.12 via a pinned Docker Python container, and unify ongoing transfers behind `online/sync-deps.{ps1,sh}` and `deploy/scripts/import-deps.sh`. Real-world Skills (such as document formatting and linting suites) depend on compiled Python libraries (`python-docx`, `openpyxl`, `lxml`, `matplotlib`, `pymupdf`), and combining npm and PyPI deltas into a single verified archive cuts air-gap transfer toil in half while eliminating host-OS wheel mismatches.

## Considered Options

- **Host-side `pip download` into a shared folder**: Requires Python on the staging machine and only downloads wheels matching the staging machine's single OS and Python version, causing `No matching distribution found` failures on teammates' machines.
- **Enterprise repository manager (Nexus / Artifactory)**: Supports both npm and PyPI in one server, but adds heavy JVM memory overhead and complex offline replication compared to two tiny filesystem-backed containers (~200 MB combined RAM).

## Consequences

- Multi-platform wheel harvesting produces larger initial archives (~100–250 MB for scientific/PDF stacks like `matplotlib` + `pymupdf`), but guarantees offline `pip install` works reliably across Windows and Linux workstations without compilers.
- Operators only need one command on each side (`sync-deps` online, `import-deps` in the intranet) for both npm and Python dependencies.
