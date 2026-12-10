# Security Policy

## Supported Versions

Only the latest release on `main` receives security fixes:

| Version | Supported |
| --- | --- |
| `1.1.x` | Yes |
| `< 1.1.0` | No |

## Security Model

Agent Relay is designed to run locally with zero LLM or network calls:

- Reads local session transcripts and `git` state read-only (with project hooks, filters, external diff, textconv, fsmonitor, and signature programs disabled).
- Writes handoffs only inside a user-owned, non-symlink `.relay/` directory (`0700`) with `0600` files, after verifying `git check-ignore` ignores the new file.
- Redacts common API key, token, and credential patterns on a best-effort basis.
- Passes sensitive project paths, session references, notes, and auto-handoff allowlists via opaque handles (`0700`/`0600` state files) or stdin rather than process arguments.
- Renders all dynamic text in QML with `Text.PlainText`.

## Reporting a Vulnerability

Please do not open a public issue for security vulnerabilities. Report them privately through GitHub Security Advisories:

https://github.com/YoussofAshraf/omarchy-agent-relay/security/advisories/new

Include reproduction steps, the affected file/line, and any relevant environment details. We aim to acknowledge reports within 48 hours and publish a fix promptly.
