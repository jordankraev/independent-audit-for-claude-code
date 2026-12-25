# Security

`/audit` runs only on your machine (or your Claude Code session), as shell scripts and Claude Code agents:

- It reads your repository and runs your project's own check scripts (typecheck, lint, test, build) as they are defined in `package.json`.
- It writes only its own files in `.claude/` (audit log, findings, rules, `.gitattributes`), a private git ref for the checkpoint, and, if you turn on the push guard, a few lines in your git pre-push hook.
- `/audit auto` adds a short block to `CLAUDE.md`, a Stop hook in `.claude/hooks/audit-stop.sh` and its entry in `.claude/settings.json`. The hook only reads git state and prints a reminder; `/audit auto off` removes all three.
- `/audit setup` also adds `.github/audit/` (a copy of the skill), `.github/workflows/independent-audit.yml`, and deny rules in `.claude/settings.json` that keep Claude's file-editing tools off the audit record. The deny rules guard against quiet edits; they are not a lock. `/audit setup off` removes them.
- `/audit ui` starts your app locally (or uses one already running) and opens its pages in a headless browser. It never clicks, types or submits anything.
- It sends nothing anywhere itself. The review is done by Claude Code, under your own account.
- The pull-request workflow runs on GitHub's runners. Without a Claude secret it runs only your checks and the secret scan. With `CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY` it runs Claude Code GitHub Actions, which sends the pull request's code to Claude under that account. Claude's tools there are limited to reading the code, a few read-only git commands, four of the skill's own commands and writing in `.audit-ci/`. It has two jobs. The first installs your packages and runs your checks, with no secrets and a token that can only read the code. The second runs no project code and works out from git which files to review, so a pull request's scripts can't skip the review (they could still fake the result of their own tests); it uses its `GITHUB_TOKEN` to read the code and write pull-request comments. Both use the base branch's copy of `.github/audit/`. The workflow file itself comes from the pull request, as GitHub does for every `pull_request` workflow, so look closely at a pull request that changes it (the audit's comment says so). Pull requests from forks don't get secrets, so they get the free checks only.
- The secret scan never prints secret values, only file and line.

To report a vulnerability, open a private security advisory on this repository (Security → Report a vulnerability) or contact the author via https://jordankraev.com. Please don't open a public issue for it.
