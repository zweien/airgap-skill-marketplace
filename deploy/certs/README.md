# Intranet Private CA Certificates

If your intranet Authentik SSO, SkillHub HTTPS reverse proxy, or internal LLM endpoint uses a private/self-signed Certificate Authority (CA), place the PEM-encoded root (and intermediate, if needed) CA certificate here as:

```text
deploy/certs/internal-ca.crt
```

Then run on the intranet host (after loading Docker images):

```bash
./deploy/scripts/build-truststore.sh
```

This generates two derived files inside `deploy/certs/` (gitignored):
- `cacerts` — JVM truststore (base container `cacerts` + `internal-ca.crt`) for `skillhub-server`
- `ca-bundle.pem` — Python CA bundle (base container CAs + `internal-ca.crt`) for `skill-scanner`

Finally, uncomment `SKILLHUB_JAVA_TOOL_OPTIONS` and `SCANNER_SSL_CERT_FILE` in `deploy/.env` and recreate `server` and `skill-scanner`:

```bash
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --force-recreate server skill-scanner
```
