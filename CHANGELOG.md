# Changelog

## 1.9 — December 2026
- Safer pull-request audits: your project's packages and tests now run on a separate machine with no secrets and no right to write. The audit that has the token never runs project code. Run `/audit setup` again in each project to get the new workflow.
- A pull request can no longer change its own audit: the audit runs from the base branch's copy, and the comment says when a pull request touches the audit's files.
- A shorter skill: Claude reads about 15% less text at the start of each audit. The instructions for `/audit auto`, `/audit setup`, `/audit guard` and pull-request audits are in their own files, read only when needed.
- Fixed in pull-request audits: a PASS verdict can't outvote failing checks, a failed package install is reported instead of "nothing to review", and pnpm and yarn projects work on Node versions without corepack.
- Fixed in `/audit setup`: running it again keeps a strict push guard strict, updates an older Stop hook, and shows the whole instruction for projects with their own git hooks; `setup off` also removes the copy it runs from; `setup status` compares every file of the copy.
- Fixed in the Stop hook: changed files with non-ASCII names (Cyrillic, accents) count, and a quick, UI or partial audit no longer hides unreviewed work.
- Fixed in snapshots: a same-size edit saved at the same moment as a commit could be missed.
- The release workflow publishes only after the build check, the lint and every test pass on Linux and macOS.

## 1.8 — December 2026
- `/audit setup`: one command makes a project hands-free. It turns on automatic audits, copies the skill into `.github/audit/`, adds a pull-request workflow, turns on the push guard on your computer, and adds deny rules that keep the builder's file-editing tools off the audit record.
- Pull-request audits (`.github/workflows/independent-audit.yml`): the free checks and secret scan on every pull request, and with a Claude subscription token or API key, the step audit through Claude Code GitHub Actions. It posts inline comments, one summary comment that each run replaces, and fails the check on a blocker. No Claude GitHub App needed.
- `/audit auto` adds a Stop hook alongside the CLAUDE.md block. When Claude is about to stop with unaudited code (a new commit, or 300+ new lines), the hook reminds it once to run /audit if the step is done. It never asks twice for the same work, stays quiet in CI, and is turned off with `AUDIT_AUTO=0`.
- Project rules carry a reason ("because …"), so the auditor can tell where a rule doesn't apply.
- Weakened-tests check: deleted, skipped or loosened tests and snapshot updates are flagged when the step's goal doesn't call for them.
- Plugin install from claude.ai (Customize → Plugins → Add marketplace) documented, with automatic sync of new versions.
- Fixed on macOS: `/audit recheck` with a list of finding IDs failed under the stock bash 3.2 (a `case` inside `$( )`). The lint check now catches this pattern.

## 1.7 — December 2026
- Published as a Claude Code plugin (`/plugin install independent-audit@jordankraev`), alongside the installer and the claude.ai skill zip.
- Public benchmark on 30 real pull requests against a plain Claude review, Claude self-review and Claude Code's published reviews (`benchmark/`).

## 1.6
- Confirmed minor findings are never dropped: every minor issue (typos, untrue comments, leftovers) is listed on one line at the end of the report.

## 1.5
- `/audit` picks the audit and says why: a recheck, the free quick check when only styling or text changed, or a step audit.
- The first audit in a project asks once: the whole project, or just recent work.
- `/audit auto`: Claude audits each finished step of the plan by itself.
- Every audit ends with a "Next:" line. Short argument hint when typing `/audit`.

## 1.4
- Step audits sweep every changed line against a fixed checklist and check both ends of everything the change connects.
- The double-check also covers fixes on deep and risky steps; trivial findings drop a level, wrong ones are dropped.

## 1.3
- Long finding lists are fixed in stages of up to eight, blockers first, each checked by a separate auditor.
- Undo a stage that made things worse (files it added are moved aside, never deleted).
- `/audit report`: the project's track record, free.

## 1.2
- Findings memory and `/audit recheck`; project rules (`/audit rules`); stack checks (npm advisories, Supabase, Cloudflare); full-audit plan coverage; double-check of blockers.
- Push guard (`/audit guard`).
- `/audit ui`: a look at the running app's pages at desktop and phone size.
- Skill zip for claude.ai.

## 1.1
- First version: free checks first, then an independent auditor reviews the changes since the last audit checkpoint.
