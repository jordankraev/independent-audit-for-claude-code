# Security

`/audit` runs only on your machine (or your Claude Code session), as shell scripts and Claude Code agents:

- It reads your repository and runs your project's own check scripts (typecheck, lint, test, build) as they are defined in `package.json`.
- It writes only its own files in `.claude/` (audit log, findings, rules, `.gitattributes`), a private git ref for the checkpoint, and, if you turn on the push guard, a few lines in your git pre-push hook.
- `/audit ui` starts your app locally (or uses one already running) and opens its pages in a headless browser. It never clicks, types or submits anything.
- It sends nothing anywhere itself. The review is done by Claude Code, under your own account.
- The secret scan never prints secret values, only file and line.

To report a vulnerability, open a private security advisory on this repository (Security → Report a vulnerability) or contact the author via https://jordankraev.com. Please don't open a public issue for it.
