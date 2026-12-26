<p align="center"><img src="assets/icon-512.png" width="96" alt=""></p>

<h1 align="center">Independent Audit for Claude Code</h1>

<p align="center"><b>A fresh, independent review after every build step. Free checks first, then an auditor that never saw your build chat.</b></p>

<p align="center">
<a href="LICENSE"><img alt="MIT licence" src="https://img.shields.io/badge/licence-MIT-D9FF43?style=flat-square&labelColor=0A0A0D"></a>
<img alt="Version 1.9" src="https://img.shields.io/badge/version-1.9-D9FF43?style=flat-square&labelColor=0A0A0D">
<a href="benchmark/"><img alt="Benchmark: 30 PRs" src="https://img.shields.io/badge/benchmark-30%20real%20PRs-D9FF43?style=flat-square&labelColor=0A0A0D"></a>
<a href="https://jordankraev.com/audit"><img alt="Page" src="https://img.shields.io/badge/page-jordankraev.com%2Faudit-D9FF43?style=flat-square&labelColor=0A0A0D"></a>
</p>

---

You build with Claude Code. At the end of a step you ask *"is this right?"*, and the same Claude that wrote the code says yes. `/audit` replaces that with a real review:

```
/audit
Running a step audit: 240 lines in 6 files since the last audit.
✓ typecheck  ✓ lint  ✓ tests  ✓ build      (your own checks, free)
→ independent auditor sweeps every changed line …
→ second auditor double-checks the blockers …

VERDICT: FAIL
BLOCKERS
1. [a3f9c] src/api/bookings.ts:42 — any signed-in user can read another user's booking
   by changing the id in the URL. Fix: compare booking.userId with the session.
FIX
2. [b71e0] src/lib/dates.ts:18 — the range filter uses < instead of <=, so bookings
   on the last day are missing.
Minor
3. [c0d2a] src/ui/Form.tsx:7 — console.log left in.

Fix them now?  › Fix all   Blockers and fixes only   Not now
```

Say *Fix all*: Claude fixes them in small stages, a separate auditor checks each stage, and you can undo a stage that made things worse.

## Why not just ask Claude to review it?

You can, and a fresh, well-prompted Claude review is good. In our benchmark it finds about as many bugs as `/audit`. The difference is everything around the review:

| | Asking Claude "review my changes" | `/audit` |
|---|---|---|
| **Who reviews** | Usually the same chat that wrote the code, already convinced it's right | A fresh auditor that never saw the build chat, every time |
| **Your own checks** | Only if you remember to ask | Typecheck, lint, tests and build run first, for free. If something broke, it stops before spending any AI |
| **What gets reviewed** | Whatever the chat thinks changed | Exactly the changes since the last audit, new files included, from a snapshot. Nothing slips through between steps |
| **How it reads the code** | A quick read | Every changed line against a fixed checklist, plus both ends of everything the change connects: callers, routes, parameter names, config keys |
| **False alarms** | Up to you to spot | Blockers, and fixes on risky steps, are double-checked by a second auditor. 95% of the findings it checked held up |
| **Memory** | Gone with the chat | Findings are saved with short IDs, so nothing is reported twice. What you decide to leave is never raised again |
| **Fixing** | One big edit | Small stages, blockers first. A separate auditor checks every stage, and you can undo a stage that made things worse |
| **Your rules** | Repeat them every time | `/audit rules`: "every page checks the signed-in user", checked on every audit |
| **Doing it every step** | Up to your discipline | `/audit auto`: Claude audits each finished step of the plan by itself, and a Stop hook reminds it before it stops with unaudited work |
| **Pull requests** | A separate tool, or nothing | `/audit setup`: every pull request gets the free checks and the same independent review, posted on the pull request, and a blocker fails the check |
| **Proof** | Nothing | `/audit report`: audits run, problems caught, fixes confirmed. For a handover or a client |

## Benchmark

30 real pull requests from [Martian's Code Review Bench](https://github.com/withmartian/code-review-benchmark), 108 known issues written by humans, one blind judge using the benchmark's own matching rule.

| Reviewer | Issues caught | Real bugs (medium+) |
|---|---|---|
| **`/audit`** | **85 / 108 (79%)** | 61 / 78 (78%) |
| Plain Claude review, fresh session, same model | 83 / 108 (77%) | **63 / 78 (81%)** |
| Claude checking "its own" work | 78 / 108 (72%) | 58 / 78 (74%) |
| Claude Code's published reviews (earlier model) | 42 / 108 (39%) | 28 / 78 (36%) |

The honest reading: `/audit` is as thorough as a careful fresh review. That's a tie within noise, not a win. It's ahead of Claude checking work it believes is its own (better on 10 PRs, worse on 4), and of its findings that were double-checked, 95% were confirmed real. A step costs about 1.7× the tokens of a plain review. Every report, verdict, prompt and script is in [`benchmark/`](benchmark/).

## Install

**As a Claude Code plugin** (recommended). In Claude Code:

```
/plugin marketplace add jordankraev/independent-audit-for-claude-code
/plugin install independent-audit@jordankraev
```

As a plugin the command is `/independent-audit:audit`. You can also just say *"audit this step"*.

**As a plugin on claude.ai** (Claude Code on the web, the desktop app, Cowork and project threads): in Customize → Plugins, choose **Add marketplace**, enter `jordankraev/independent-audit-for-claude-code`, install **independent-audit**, and turn on **Sync automatically** so new versions arrive by themselves. It also syncs to Claude Code on your computer when you're signed in with the same account.

**With the installer** (gives you the short `/audit`), on macOS, Linux, WSL or Git Bash:

```bash
curl -fsSLo audit-install.sh https://raw.githubusercontent.com/jordankraev/independent-audit-for-claude-code/main/dist/audit-for-claude-code.sh
bash audit-install.sh            # for every project on this computer
bash audit-install.sh --project  # or into one project, committed, so browser sessions have it too
```

**On claude.ai** (any device): download `audit-skill.zip` from the [latest release](https://github.com/jordankraev/independent-audit-for-claude-code/releases/latest) and upload it in Customize → Skills. Use this or the claude.ai plugin, not both, or you'll have two audit skills.

Requirements: git, bash. Node only for `/audit ui`, `/audit auto` and `/audit setup`. Nothing runs in the background, and nothing leaves your machine except what Claude Code itself sends (and, once you run `/audit setup`, what the pull-request workflow sends from GitHub).

**Updating.** The plugin on claude.ai with *Sync automatically* updates itself; in Claude Code, `/plugin marketplace update jordankraev`. With the installer, run it again (your audit records are kept). With the skill zip, upload the one from the latest release. In a project set up with `/audit setup`, run `/audit setup` again to refresh the copy in `.github/audit/`. What changed in each version is in the [releases](https://github.com/jordankraev/independent-audit-for-claude-code/releases) and [CHANGELOG.md](CHANGELOG.md).

## Commands

| Command | What it does |
|---|---|
| `/audit` | Picks the right audit by itself: a recheck if fixes are waiting, the free quick check if only styling or text changed, otherwise a step audit (on the stronger model for logins, payments, user data and databases) |
| `/audit menu` | The main options, recommended first |
| `/audit quick` | Your checks and scans only, no AI review, no cost |
| `/audit deep` | Step audit on the stronger model |
| `/audit full` | The whole project, split into areas, plus a check that the parts fit together and match the plan |
| `/audit ui` | Opens your app at desktop and phone size and checks its pages. Only looks: never clicks or submits |
| `/audit auto` | Turns on automatic audits after each finished step of the plan: a short block in CLAUDE.md, plus a Stop hook that reminds Claude once before it stops with unaudited work |
| `/audit setup` | Hands-free in one go: automatic audits, an audit of every pull request on GitHub, the push guard, and rules that keep the builder's edit tools off the audit record |
| `/audit report` | The project's track record. Free |
| `/audit findings` · `rules` · `guard` · `accept` · `recheck` | Open findings, project rules, a push guard, skip a step on purpose, recheck fixes |

## How it works

```mermaid
flowchart LR
  A[Build step done] --> B[Snapshot + changes since last audit]
  B --> C{Your checks: typecheck, lint, tests, build}
  C -- newly failing --> X[Stop: FAIL, no AI spent]
  C -- pass --> D[Fresh auditor sweeps every changed line]
  D --> E[Second auditor double-checks blockers]
  E --> F[Verdict + findings saved]
  F --> G{Fix them now?}
  G -- yes --> H[Fix in stages] --> I[Separate auditor checks each stage] --> F
```

The checkpoint is a private git ref plus a log in `.claude/audit-log.md` that you commit with your work, so the next audit, on any machine or in a browser session, starts exactly where the last one ended.

### Pull requests (`/audit setup`)

`/audit setup` copies the skill into `.github/audit/` and adds `.github/workflows/independent-audit.yml`. On every pull request it runs your typecheck, lint, tests and build plus the secret scan, which needs no key. With a `CLAUDE_CODE_OAUTH_TOKEN` secret (your Claude subscription: run `claude setup-token`) or, with `/audit setup --api-key`, an `ANTHROPIC_API_KEY` secret, it also runs the step audit with [Claude Code GitHub Actions](https://code.claude.com/docs/en/github-actions): inline comments on blockers and fixes, one summary comment that each run replaces, and a failed check on a blocker. Drafts wait until they're ready. Pull requests from forks get the free checks only, because GitHub doesn't give them secrets. The workflow uses the job's own `GITHUB_TOKEN`, only in the job that never runs your project's code, so the Claude GitHub App isn't needed. Run `/audit setup` again to update the copy, and `/audit setup off` to remove it.

The Stop hook runs wherever Claude Code reads the repository's `.claude/settings.json`: on your computer, in Remote Control, and in single-repository web sessions. Threads in a claude.ai project don't run repository hooks, so there the CLAUDE.md block does the job alone.

## Development

Edit only `src/`, then `python3 build.py` (writes `dist/` and `plugins/`), `npm test` (the regression tests), `npm run lint` (bash 3.2 and BSD compatibility). CI runs the tests on Linux and macOS.

To release: bump `VERSION` in `build.py`, add a CHANGELOG entry and `docs/releases/vX.Y.md` (plus an optional one-line `vX.Y.title`), and merge to main. The release workflow runs the lint and all tests on Linux and macOS, then publishes `vX.Y` with the skill zip and the installer attached.

## Credits

Built by **[Jordan Kraev](https://jordankraev.com)**: founder and product builder, CTO at [xpand.](https://xpand.bg). If `/audit` saves you a bad deploy, a ⭐ helps others find it.

[MIT licence](LICENSE). Benchmark data from [Martian's Code Review Bench](https://github.com/withmartian/code-review-benchmark), MIT licence.
