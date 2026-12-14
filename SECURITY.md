# Security Policy

## Scope

YURA Core is a local-first desktop application designed with strict separation between local execution and external model providers.

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities (such as sandbox escapes, unauthorized external network transmission, authentication bypasses, or privilege escalation).

Instead, report security issues privately to the repository maintainers once a private security contact channel (e.g. GitHub Security Advisories) is enabled prior to public release.

## Security Boundaries

- **Local Storage Isolation**: YURA Core refuses to open `~/Library/Application Support/YURA` to protect personal data separation.
- **Loopback Enforcement**: Local Ollama inference rejects remote/cloud-hosted models and redirects.
- **Process Sandboxing**: Optional OpenCode ACP integration runs under macOS `/usr/bin/sandbox-exec` restricted to a per-session temporary directory and localhost.
- **External Transmission**: Requires explicit user confirmation with full payload inspection.
