# Changelog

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
