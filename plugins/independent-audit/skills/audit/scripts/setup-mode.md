<!-- part of /audit for Claude Code (audit-for-claude-code) -->

# /audit auto, setup and guard

Read from SKILL.md, section 0, when one of these three was asked for. H is the folder this file is in.

## auto (optionally `on` or `off`)

Run `bash H/auto.sh status`. With no `on`/`off`, ask with AskUserQuestion: "Automatic audits are <on/off> for this project. With them on, Claude runs /audit by itself each time it finishes a step of the plan." Options: **Turn on** / **Turn off** (the one that changes it, first) and **Leave it**. Then run `bash H/auto.sh on` or `off` and pass on what it prints in plain words. It works in two layers, because neither reaches every kind of session: a short block in CLAUDE.md, which every session reads (project threads included), and a Stop hook (`.claude/hooks/audit-stop.sh`, registered in `.claude/settings.json`), which runs in Claude Code on the user's own computer, in Remote Control and in single-repository web sessions, but not in project threads. When Claude is about to stop with unaudited code since the last audit and there's a new commit or 300+ new lines since it last asked, the hook asks Claude once to run /audit if a step has just finished. It never runs an audit itself and never asks twice for the same work, so it can't trap a session. After turning it on, say in one line: commit CLAUDE.md and .claude/ so other sessions do it too; you can still say "skip the audit" for a step; small fixes and questions don't trigger it. If it says the hook wasn't added (no node), say the CLAUDE.md block still does the job. Stop.

## setup (optionally `status`, `off` or `--api-key`)

One-time setup for hands-free audits. Don't ask first: the user typed it. Run `bash H/setup.sh` (or `bash H/setup.sh status` / `off`). It turns automatic audits on (above); copies this skill into `.github/audit/`, so the pull-request audit and sessions without the skill use the same checks (audits skip that folder); adds `.github/workflows/independent-audit.yml`; adds deny rules to `.claude/settings.json` so the builder can't change the audit record or the pull-request audit with its file-editing tools (the helpers write those through scripts; it's a guard against quiet edits, not a lock, since a shell command still could); and on the user's own computer turns on the push guard in warn mode. Pass on its lines as a short list in plain words, then its YOUR TURN steps as they are, with the secret link. The AI review uses the user's Claude subscription (the CLAUDE_CODE_OAUTH_TOKEN secret, made with `claude setup-token`); if the user would rather use an API key, run it again with `--api-key`. Then:

- In a web session, whose copy of the project is thrown away, commit what it added or changed (CLAUDE.md, `.claude/settings.json`, `.claude/hooks/`, `.github/`) as one commit "audit: set up automatic audits (/audit setup)" and push it, or none of it survives. On the user's own computer, don't commit: say the files go with the next commit.
- Say once what the pull-request audit does: on every pull request it runs the free checks (the project's tests and build, the secret scan) and, once the secret is added, an AI review that posts its findings on the pull request and fails the check on a blocker. Drafts wait until they're ready, and pull requests from forks get the free checks only. Each run uses GitHub Actions minutes and, with the token, the user's Claude plan's usage.
- Running `/audit setup` again later updates the copy and the workflow to this skill's version; `/audit setup status` says when the copy is out of date.
Stop.

## guard

Run `bash H/guard.sh status`, then ask with AskUserQuestion: **Warn (Recommended)** (pushes with unaudited work or open blockers show a warning), **Strict** (such pushes are stopped; `git push --no-verify` still pushes), **Off**. Run `bash H/guard.sh on`, `on --strict` or `off` and pass on what it prints. Say once that it works for pushes from this computer only (git hooks don't travel with the project, so browser sessions don't have it) and covers `git push`, not deploys made some other way. Stop.
