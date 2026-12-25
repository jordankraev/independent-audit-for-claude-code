---
name: audit
description: Independent audit of the work done since the last audit, or of the whole project with "full". Runs the project's own typecheck/lint/tests/build and secret scans first (free), then fresh auditor agents with no chat history review the code against the plan. Use when the user types /audit, or says a build step is finished and asks to check, audit or review it.
argument-hint: "[menu | quick | deep | full | ui | auto | setup | report]"
---
<!-- part of /audit for Claude Code (audit-for-claude-code) -->

# Audit

Goal: catch bugs, security holes and unfinished work — cheaply, and without the builder grading its own work.

## 0. Find the helpers and pick the mode

From the project root, find the helper scripts (first match wins) and call that folder H below. The first place is the `scripts` folder of this skill's own folder (its base directory), where the helpers come with the skill when it was uploaded to a Claude account; if `${CLAUDE_SKILL_DIR}` in the line below still shows as written rather than as a path, replace it with that base directory's path before running it.

```
for d in "${CLAUDE_SKILL_DIR}/scripts" .claude/skills/audit/scripts .github/audit/scripts ~/.claude/skills/audit/scripts ~/.claude/audit; do [ -f "$d/setup-mode.md" ] && echo "$d" && break; done
```

The auditor's instructions are in the first of these that exists: `auditor.md` in this skill's own folder, `.claude/agents/auditor.md`, `.github/audit/auditor.md` (the project's copy from `/audit setup`), `~/.claude/agents/auditor.md`.

If nothing is found (or only an older version without `setup-mode.md`): tell the user in one line to install the helpers: upload audit-skill.zip in Customize > Skills on claude.ai (it carries them, for every project and session), or on their computer run `bash audit-for-claude-code.txt` (the file from the install page). Then run a reduced audit: BASE is `HEAD` if there are uncommitted changes, otherwise `HEAD~1` (or `git hash-object -t tree /dev/null` if there is only one commit); run the project's typecheck/lint/test/build scripts yourself; give one auditor the brief from step 2 with `DIFF: git diff <BASE> -- <file>`, plus the new files that diff can't show (`git ls-files --others --exclude-standard`), to be read whole; skip the checkpoint. Full mode needs the helpers. If the auditor's instructions file is missing too, tell the general-purpose agent instead: "You are an independent, read-only auditor. Read the diff, check it meets the GOAL, then bugs, security and data safety. Every finding needs file:line and what would go wrong; never quote secret values. Reply with VERDICT (PASS, PASS_WITH_NOTES or FAIL), then BLOCKERS, FIX and NITS (minor issues, one line each)."

Installed as a Claude Code plugin, the command is `/independent-audit:audit`: read `/audit` below as that.

| Command | What it does | When |
|---|---|---|
| `/audit` | Picks the right audit by itself: a recheck when the last audit's findings are waiting to be confirmed, the free quick check when only styling or text changed (.css, .md), otherwise a step audit | Any time; this is the usual one |
| `/audit menu` | Shows the main options to choose from | When you want a different kind of audit |
| `/audit auto` | Turns automatic audits on or off for this project: Claude runs `/audit` by itself when it finishes a step of the plan (a CLAUDE.md block, plus a Stop hook that reminds it before it stops with unaudited work) | Part of `/audit setup`; on its own if you don't want the pull-request part |
| `/audit setup` | Sets the project up hands-free in one go: automatic audits after each step, an audit of every pull request on GitHub (free checks, plus an AI review posted on the pull request), the push guard, and rules that stop the builder editing the audit record | Once per project, at the start; again to update it |
| `/audit step` | Reviews only changes since the last audit | After each finished build step |
| `/audit quick` | Free checks and scans only, no AI review. Doesn't move the checkpoint. | Small tweaks: copy, styling |
| `/audit deep` | Step audit with a stronger model | Login, payments, user data, DB changes |
| `/audit full` | Whole project, split into areas, plus an integration check | Before launch or handover, inherited code, first audit of an existing build |
| `/audit ui` | Opens the app in a browser at desktop and phone size and checks its pages; never clicks or submits anything | After changing pages, styles or components, and before launch |
| `/audit recheck` | Confirms the open findings are fixed, and reviews only the fixes | Runs by itself after "Fix all"; or after fixing findings yourself |
| `/audit findings` | Lists every finding still open, no checks, no review | Before a launch, or to see what's left |
| `/audit rules` | Shows this project's rules, to add or remove one | When something must always hold, e.g. "every page has a Bulgarian version" |
| `/audit guard` | Turns the push guard on or off for this project | So nothing gets pushed unaudited by accident |
| `/audit report` | The project's track record: audits run, problems caught, fixed and confirmed, still open. No AI, no cost | For a handover, a client, a portfolio, or to see how a build went |
| `/audit accept` | Marks the current state as audited, no checks, no review | Skipping a step on purpose |

- **An argument was given:** go straight to that mode.
- **No argument:** pick the audit yourself. Run `bash H/collect.sh --scope` (fast; no checks), then, first match wins:
  - FIRST_AUDIT is yes → this is the first audit in this project, so ask one question with AskUserQuestion: "First audit in this project. What should it cover?" Options: **Whole project (Recommended)** ("a full audit; best for a build that already exists"), **Just recent work** ("a step audit of <BASE note, in plain words>; best for a brand-new project"). When STATUS is NOTHING_TO_AUDIT or BASE says "no commits yet", the two would be the same or the second would find nothing, so offer **Whole project (Recommended)** and **Not now** instead. Run the one chosen. If AskUserQuestion isn't available, ask in one line and wait. This is the only time `/audit` asks before running.
  - RECHECK_READY starts with yes → **recheck**.
  - STATUS is NOTHING_TO_AUDIT → say in one line that nothing changed since the last audit, and that `/audit full` reviews the whole project and `/audit findings` lists what's still open. Stop.
  - CHANGE_KIND is light (only styling or plain text changed: .css and similar, .md other than CLAUDE.md, AGENTS.md and files under .claude/) → **quick**: the free checks and scans, no AI review. Quick doesn't move the checkpoint, so the next step audit still reviews these files with the code around them.
  - Otherwise → **step** (section 3a moves risky changes to the stronger model).

  Say what you're running and why in one line before starting, then carry on without waiting. For example: "Running a step audit: 240 lines in 6 files since the last audit." / "Only styling and text changed, so running the free quick check; the next step audit reviews them too." / "Running a step audit on the stronger model: this change touches login." End that line with "(/audit menu for other options)" only on the first audit of a session.
- **menu:** run `bash H/collect.sh --scope` and `bash H/auto.sh status`. Then let the user choose with AskUserQuestion. Question: "Which audit? <SIZE line, in plain words> since the last audit. Or type: ui, findings, report, rules, guard, accept, or 'auto' (now <on/off>)." Four options, the one `/audit` with no argument would pick first and marked (Recommended), short plain descriptions:
  - **Recheck** "Confirm the last fixes, review only them" (only when RECHECK_READY starts with yes);
  - **Step** "Review what changed since the last audit";
  - **Quick (free)** "Your own checks and scans only, no AI review";
  - **Deep** "Step audit on the stronger model, for login, payments, user data";
  - **Full** "The whole project, before launch or handover".
  Keep four: drop Deep when Recheck is offered. If it says NOTHING_TO_AUDIT, say so and offer **Full**, **Findings** ("List what's still open") and **Report** ("Track record, free") instead (and Recheck first if RECHECK_READY starts with yes). When Recheck isn't offered but findings are open, add why in a few plain words from RECHECK_READY. If AskUserQuestion isn't available, show the table and wait.
- **auto**, **setup** or **guard** (with their options): read `H/setup-mode.md` and follow its part for that command. Stop.
- **When a Stop hook message starting "Audit check:" arrives** (from the hook that `/audit auto` adds): if a step of the plan has just finished, say so in one line and run `/audit` with no argument; otherwise (mid-step, a small fix, a question, or the user said to skip) end the turn without mentioning it. It's a reminder, not an order, because only you know whether the step is done.
- **accept:** don't run any checks. Run `bash H/checkpoint.sh ACCEPT "accepted without review"`, confirm in one line, stop.
- **findings:** run `bash H/findings.sh list open` and show them grouped BLOCKER → FIX → NIT, with each ID. Add the counts from `bash H/findings.sh count accepted` and `count fixed` in one line. Stop.
- **report:** run `bash H/findings.sh report` and show it as a short list, wording unchanged (keep its last line). If the user wants to share it, offer to make it a page. Stop.
- **rules:** run `bash H/rules.sh list` and show it. If the user wants a rule added, write it as `[kind] rule in plain words, because <why it matters> (BLOCKER or FIX)` using a kind from the auditor's list. The reason is what lets the auditor tell where a rule doesn't apply, so if it isn't obvious, ask the user for it in the same line as showing the rule. Show it, and only after they agree run `bash H/rules.sh add "<rule>"`. To remove one, `bash H/rules.sh remove <number>`. Stop.
- **ui:** go to section 3d.
- **recheck:** continue with `--recheck` below. If it answers NOTHING_TO_RECHECK, tell the user the reason from RECHECK_READY in plain words, then run a step audit instead.

## 1. Free checks first

Run `bash H/collect.sh` for step, quick and deep, `bash H/collect.sh --recheck` for recheck, or `bash H/collect.sh --full`, with the Bash tool's longest timeout (10 minutes); if the project's checks take longer than that, run it in the background and read the output when it finishes. Options: for **deep** audits, prefix `AUDIT_DEPS=1` (checks packages and stack config even if unchanged); if the user says the step started at a particular commit, prefix `AUDIT_BASE=<commit>`; for a slow build, prefix `AUDIT_SKIP_BUILD=1`.

Read the output, then apply these rules in this order:

1. `STATUS: NOT_A_GIT_REPO` → stop. Tell the user the audit needs git and offer: `git init && git add -A && git commit -m "baseline"`. `STATUS: SNAPSHOT_FAILED` or `BAD_AUDIT_BASE` → stop and pass on the reason in plain words; log nothing.
2. `STATUS: NOTHING_TO_AUDIT` → say so in one line and stop. `STATUS: NOTHING_CHANGED` (recheck) → nothing changed since the last audit. If `bash H/findings.sh brief <RECHECK_OF>` lists nothing to recheck (every finding was accepted or fixed), the review stands: run `bash H/checkpoint.sh NOTES "recheck: findings accepted, nothing changed"` and say the checkpoint moved. Otherwise say the open findings aren't fixed yet, log nothing, and stop.
3. BASE says "no checkpoint found" → tell the user in one line that only the last commit and uncommitted work are covered, and that naming the commit where the step started (AUDIT_BASE) widens it.
4. `SECRETS_FLAGGED` above 0 → a BLOCKER in every mode, so the verdict is FAIL whatever the auditors say. Give file:line only; never repeat the value. Record each as `BLOCKER|secret|<file:line>|Possible secret (fp:<the 7 characters after fp:>)`, so it's recognised if the user accepts it and its line later moves. Secrets listed as "accepted earlier" aren't counted and aren't reported again; nor is one that `findings.sh add` answers "accepted earlier" for. The same goes for env files (rule 7).
5. `STATUS: CHECKS_FAILED` (checks that broke since the last audit):
   - In **quick** mode, go straight to rule 10 (quick never reviews, so there's nothing to stop or ask).
   - `BASELINE: none` → there's no record of these checks from an earlier audit, so they may have been failing before this step. Ask: continue the review and record them as already failing, or stop with FAIL?
   - `BASELINE: known` → they broke in this step. Verdict FAIL; show the error lines. In step, deep and recheck, stop here without spawning an auditor (no point paying to review code that doesn't build or pass its tests); in full, ask whether to continue.
6. `KNOWN_FAILING` other than `-` → one line: these were already failing at the last audit; continue. Their error lines are still printed: if any point at files changed in this step, add that as a FIX finding.
7. `ENV_FILES` above 0 → a FIX finding: those env files will be committed. Unless they're also in the secrets list, they're not a blocker.
8. Stack checks (each is `-` when it didn't apply; "skipped (…)" is one line in the report, not a finding):
   - `DEPENDENCIES`: critical vulnerabilities → one BLOCKER, high → one FIX, kind `deps`, naming the packages; the fix is usually `npm audit fix` or updating that package.
   - `CLOUDFLARE`: each problem listed → a NIT, kind `config`.
   - **Weakened tests** (not a collect.sh line; run it yourself, free, in every mode but quick): read the diff since BASE of changed test files (paths containing `test`, `spec` or `__tests__`, and snapshot files). Each place where the change deleted a test, added `.skip`, `.only`, `xit` or `@skip`, loosened an assertion (an exact value replaced by `toBeTruthy`, `any` or a wider range, or an `expect` removed), or updated a snapshot alongside code changes → a FIX, kind `other`, at its file:line, summary starting "Test weakened:". Builders do this to get checks green, and it hides exactly the bugs the checks exist to catch. When the GOAL removes or changes that behaviour on purpose, it isn't a finding.
   - `SUPABASE`: when the schema changed or the mode is full or deep, and a Supabase tool for security advisors is available in this session, run it (security advisors) for the project named. If it says "project unknown", list the projects through the connector and ask the user which one, once per audit. ERROR level → BLOCKER (kind `auth-check` for missing row-level security or policies, `config` otherwise), WARN → FIX, INFO → ignore. If no such tool is available or it can't reach the project, one line: "Supabase security advisors: not checked (connect the Supabase connector to include them)." Advisors report the live database, not the code, so say so next to those findings.
9. `LEFT OUT` → changed files that weren't put up for review as build output, lockfiles, media or minified code. If any is real source code (for example a `build/` folder of scripts rather than generated output), it must be reviewed: add it to the brief's FILES (in a full audit, to an area). With `STATUS: DEPS_ONLY`, that means a review of those files instead of rule 10: a step audit (sections 2 and 3a), or in a recheck a recheck auditor with them as FILES.
10. Mode **quick**, or `STATUS: DEPS_ONLY` (no code changed: only lockfiles, build output, media or minified files) → first record the findings as in section 4 (secrets, env files, failing checks, stack findings; one that `findings.sh add` answers "accepted earlier" for doesn't count). Verdict FAIL if a secret, a failing check or a stack-check BLOCKER is left, NOTES if there are env files, leftovers, known-failing checks or other stack findings, otherwise PASS. Quick: run `bash H/checkpoint.sh QUICK "<verdict>: <summary>"`; quick never moves the checkpoint, so the next step audit still reviews this code. DEPS_ONLY: run `bash H/checkpoint.sh <PASS|NOTES|FAIL> "packages: <summary>"`. DEPS_ONLY in a **recheck**: no code changed, so the only finding a check can confirm fixed is a `deps` one recorded from the DEPENDENCIES line (rule 8; not one an auditor reported), after `npm audit fix`: only when DEPENDENCIES actually ran (it shows counts, not `-` or "skipped") and shows 0 at that finding's level (0 critical for a BLOCKER, 0 critical and 0 high for a FIX), mark it `bash H/findings.sh set fixed <ID>`. Never mark a secret finding fixed this way: the scan reads only changed lines, so a key still in the code isn't seen. If `bash H/findings.sh brief <RECHECK_OF>` still lists any finding to recheck, report the checks and scans, say those findings aren't fixed yet, and log nothing. Only when none is left, log `bash H/checkpoint.sh <PASS|NOTES|FAIL> "recheck: packages: <summary>"`. Report, end with a "Next:" line (section 4), and stop.

If you stop at rule 5 before any review (not quick), the verdict the user sees is FAIL, but log it with `bash H/checkpoint.sh STOPPED "<what failed>"` (for a recheck, start the summary with "recheck:"), so a later recheck can't skip this step's review.

## 2. Write a neutral brief (max ~12 lines)

- **MODE**: STEP, RECHECK, FULL or INTEGRATION (deep is STEP on a stronger model).
- **GOAL**: step mode → the step's goal, copied from the build plan (PLAN.md, CLAUDE.md, docs/) or the user's request, verbatim where possible. Full mode → what the whole product should do, from the plan or README.
- **OUT OF SCOPE**: only things the plan explicitly leaves for later.
- **BASE, SNAPSHOT, SIZE, DIFF, FILES / AREA**: copied from the collect output.
- **KNOWN FINDINGS**: the output of `bash H/findings.sh brief`, as it is. For a recheck, `bash H/findings.sh brief <RECHECK_OF>` instead: it lists the findings to verify apart from older ones.
- **PROJECT RULES**: the output of `bash H/rules.sh brief`, as it is (it says "none" when the project has no rules).
- **PLAN** (full mode only, for the integration auditor): the path of the build plan (PLAN.md, a docs/ plan, or the plan section of CLAUDE.md), if there is one.

Do **not** include your opinion of the code, what went well, reasons behind decisions, or chat history. The auditor must judge the code, not your account of it.

## 3a. Step and deep: one auditor

The auditor sweeps every changed line against a fixed list of questions and checks both ends of everything the change connects, so a step audit takes a couple of minutes.

Launch the `auditor` agent (Agent/Task tool; installed as a plugin it is `independent-audit:auditor`) with the brief plus the full collect output. If no `auditor` agent type is available, launch a general-purpose agent whose first instruction is: "Read <the auditor's instructions file found in section 0, as a full path> and follow it exactly as your instructions." Then the brief and collect output.

Model: Sonnet by default. Use **Opus** for `deep`, or when the change touches auth, payments or money, personal data or DB migrations, or SIZE is LARGE. In those cases also tell the user in one line that this step deserves their strongest model.

LARGE (1000+ lines): mention that smaller steps give cheaper, sharper audits. Over ~2500 lines: ask before spawning whether to run a full-style audit by area instead.

**Recheck:** one auditor, MODE: RECHECK, on Sonnet (Opus if a finding to recheck is a BLOCKER about auth, payments or personal data). It verifies the last audit's findings and reviews only the fixes. If its SCOPE line names new work, log the result with `checkpoint.sh PARTIAL "recheck: …"` instead of the verdict (the checkpoint doesn't move). If this recheck was picked automatically (`/audit` with no argument, or after fixing), report it and then go straight on to a step audit in the same run (section 1 without `--recheck`), so the new work is reviewed without the user having to ask; after an explicit `/audit recheck`, tell the user that the next `/audit` will review the new work as a step audit. **Whenever a recheck is logged PARTIAL** (for new work, or for files it didn't review), don't retag the STILL OPEN findings and record its new findings with `AUDIT_SNAP=<RECHECK_OF>` instead of the SNAPSHOT: an explicit recheck starts from the same audit, so it must find all of them. When a step audit follows (in the same run or later), the next recheck starts from that step audit instead; checkpoint.sh then moves the findings the recheck left open onto it by itself, so nothing to do.

## 3b. Full: area auditors + integration pass

1. **Split into areas** from the AREAS map: 3–8 areas grouped by purpose (e.g. auth, API, database, UI, config/infra), each ideally under ~4000 lines. If the map ends with "+N more folders", read the full list from the file it names: every folder goes into an area. Leave out only generated code, vendored libraries, fixtures and static content, and name what you left out in the report.
2. **Confirm cost before spawning.** One line, e.g. "Full audit: 14k lines in 6 areas (2 on Opus) + integration pass + UI check (1 screenshot review), and a double-check if a blocker is found. Go?" and wait. For a large or important build, also suggest switching to their strongest model first.
3. **Spawn all area auditors in one message** so they run in parallel. Each gets MODE: FULL, GOAL, SNAPSHOT, its AREA (folder list), KNOWN FINDINGS, PROJECT RULES and the SCANS section. Model: Opus for auth, payments, personal data and DB areas; Sonnet for the rest.
4. **Then one integration auditor** (Opus), MODE: INTEGRATION, with the plan, the AREAS map, SNAPSHOT, KNOWN FINDINGS, PROJECT RULES and every area report as written.
5. **UI check:** run section 3d, steps 1–3.
6. **Merge** into one report: drop duplicates, rank all findings BLOCKER → FIX → NIT, with every NIT on one line in a compact block at the end. Mark each finding with its area. Put the integration auditor's PLAN COVERAGE at the end as it is. It's a report: never edit the plan from it.

## 3c. Double-check

Spawn one more auditor before reporting, MODE: VERIFY, when an auditor reported at a file:line (not the findings from scans, stack checks or the UI check, whose places have no code to read):
- a BLOCKER (in a recheck, a NEW one), in any mode; or
- a FIX, in a `deep` audit or a step audit that ran on Opus.
What it gets: in a step audit, every BLOCKER and FIX at a file:line; in a recheck, only the NEW ones (findings it lists as STILL OPEN or PARTLY are already recorded and keep their severity); in a full audit, only the BLOCKERs. Label them B1, B2, … for blockers and F1, F2, … for fixes, each followed by the finding exactly as written, and add SNAPSHOT. Same model as the auditor that found them (Opus if any came from Opus). Then, by label:
- CONFIRMED MATTERS → stays as it is.
- CONFIRMED MINOR → one step down: a BLOCKER becomes a FIX, a FIX becomes a NIT. Not for "Breaks rule <n>" findings: the owner set their severity, so they stay. Nothing confirmed real is dropped: demoted findings join the NITs.
- UNSURE → stays, marked [unconfirmed] with the verifier's line. "UNSURE — not checked" (the verifier ran out of budget) → stays, marked [not double-checked].
- REFUTED → drop it from the report and don't record it. Add one line at the end: "Dropped after double-check: <finding> — <verifier's evidence>", so the user can still see it.

## 3d. UI check (`/audit ui`, and part of `/audit full`)

It opens the app's pages in a headless browser and only looks: it never clicks, types or submits anything, and doesn't follow links that look like they change something.

1. Run `bash H/collect.sh --snapshot`. It prints the snapshot's hash; write that hash itself wherever <SNAP> appears below (shell variables don't carry over between Bash calls). If it prints a STATUS line instead, stop and pass on the reason. Then run `node H/ui.mjs` with the Bash tool's 10-minute timeout. Add `--url <address>` if the user says the app is already running there, or `--pages /a,/b` for pages it should include. Project settings, if any, live in `.claude/audit-ui.json` (`start`, `url`, `pages`, `static`).
2. Read the STATUS line:
   - `UI_SKIPPED (<reason>)` → tell the user the reason in plain words. If no browser was found, offer once to run `node H/ui.mjs --install-browser` (a one-time download of about 100 MB; the usual case in browser sessions), then run the check again. If the app couldn't start, offer to save `.claude/audit-ui.json` with the start command or address the user gives; show it and write it only when they agree. In a full audit, add one line about it to the report and carry on. Otherwise log `bash H/checkpoint.sh UI "skipped: <reason>"` and stop.
   - `UI_PROBLEMS` or `UI_CLEAN` → record them: `AUDIT_SNAP=<SNAP> bash H/findings.sh sync ui <checked file> < <problems file>` (both paths are on the FILES line). That adds what's new and marks earlier UI findings fixed where the page no longer shows them.
3. **Screenshots:** pick up to 6 phone screenshots from the SCREENSHOTS list: the pages the latest work most likely changed first (from recent commits, `git diff --stat`, or the user's request), then the home page. Spawn one auditor, MODE: UI, on Sonnet, with the GOAL, those screenshot paths with their pages, KNOWN FINDINGS from `bash H/findings.sh brief` and PROJECT RULES from `bash H/rules.sh brief`. Record what it reports with `AUDIT_SNAP=<SNAP> bash H/findings.sh add` (place `look:<page> (phone)`), and its FIXED IDs with `set fixed`.
4. **Report:** the check's problems and the screenshot findings together, BLOCKER → FIX → NIT, with IDs; pass on the SKIPPED, NOT CHECKED, PARTLY CHECKED, NOT FOLLOWED and OTHER SITES lines as they are. The verdict is decided as in section 4. Log `bash H/checkpoint.sh UI "<PASS|NOTES|FAIL>: <summary>"`. A UI check never moves the checkpoint. In a full audit, these go into the merged report instead, and the full audit's own checkpoint line covers it.

## 4. Report

The verdict: FAIL if any BLOCKER (including flagged secrets), PASS_WITH_NOTES if only FIX/NIT, otherwise PASS.

Show BLOCKER and FIX findings in full, then all NITs together at the end under **Minor**, one short line each (ID, file:line, the problem), so the real bugs aren't crowded out. Never leave a reported NIT out of the report.

Relay the auditor reports as written — don't soften them, re-argue them, or add your own findings. If you believe a finding is wrong, add one line with evidence and let the user decide.

**Record the findings** (every mode except accept and findings), so later audits remember them:
- New findings, including flagged secrets (BLOCKER, kind `secret`), env files (FIX, kind `secret`), stack-check findings and failing checks you added as findings: pipe them to `AUDIT_SNAP=<SNAPSHOT> bash H/findings.sh add`, one line each, `SEVERITY|kind|file:line|summary` with the summary in 20 words or fewer. In a recheck that won't be logged with its own PASS, NOTES or FAIL (it's logged PARTIAL or STOPPED, or nothing is logged), use `AUDIT_SNAP=<RECHECK_OF>` instead: an explicit `/audit recheck` starts from that same audit, so it must find these too (when a step audit follows in the same run, see section 3a). Show the ID it prints next to each finding in the report, e.g. `1. [a3f9c] src/api/x.ts:42 — …`.
- IDs the auditor listed under FIXED, or as FIXED in a recheck: `bash H/findings.sh set fixed <IDs>`. STILL OPEN and PARTLY stay open: run `bash H/findings.sh retag <SNAPSHOT> <those IDs>`, so the next recheck includes them (not when the recheck is logged PARTIAL; see 3a).
- End the report with one line from `bash H/findings.sh count open` and `count blockers`, e.g. "Still open overall: 4 findings (1 blocker) — /audit findings lists them." Findings left open from earlier steps don't change this step's verdict.

**Code nobody reviewed never counts as audited.** If an auditor's NOT COVERED names files or folders, either spawn one more auditor (same mode and brief) for just those, or, if that would cost too much, log `bash H/checkpoint.sh PARTIAL "<verdict>: <summary>; not reviewed: <files>"` instead of PASS, NOTES or FAIL (for a recheck, start it with "recheck: "). The verdict the user sees doesn't change; PARTIAL only keeps the checkpoint put. After a step, deep or full audit, the next audit must be a step audit (a recheck isn't offered), so those files get reviewed; after a recheck, the next `/audit` runs a step audit, which includes those files (an explicit `/audit recheck` starts from the same audit, and its diff includes them too). Tell the user which files weren't reviewed. The same applies to source folders a full audit put in no area (generated code, vendored libraries, fixtures and static content left out on purpose don't count, but name them in the report).

Then run `bash H/checkpoint.sh <PASS|NOTES|FAIL> "<summary, max 12 words>"` (PASS_WITH_NOTES → NOTES; start the summary with "full:" for full audits and "recheck:" for rechecks). It saves the snapshot taken when the audit started, so anything edited during the audit is still covered next time. A FAIL doesn't move the checkpoint.

`.claude/audit-log.md`, `.claude/audit-findings.md`, `.claude/audit-rules.md` and `.claude/.gitattributes` (which lets branches merge these files without conflicts) should be committed with the work: they're how a fresh copy of the project (such as a browser or phone session) knows where the last audit ended and what is still open. If checkpoint.sh warns that the log is gitignored, pass that on.

**Browser and phone sessions** (`echo $CLAUDE_CODE_REMOTE` prints `true`): the copy of the project is thrown away when the session ends, so after logging, save the record: run `bash H/checkpoint.sh SAVE` (it commits only those audit files, never other work), then, only if it printed "Committed…" or "already committed", push the current branch (`git push`, or `git push -u origin HEAD` if it has no upstream yet) and say in one line that the audit record was saved and pushed. If it printed anything else (files gitignored, a merge or similar in progress, a commit hook refused it), or the push fails, pass that on in one line and say that the next session won't see this audit's record until it's committed and pushed. On the user's own computer, don't commit; the files go with the next commit.

- A step or deep audit changed pages, styles or components (`.html`, `.css`, `.scss`, `.tsx`, `.jsx`, `.vue`, `.svelte`, `.astro` files) → end with one line suggesting `/audit ui`.
- PASS → one line, then the Next: line, done.
- **End every audit with one "Next:" line** in plain words, after any tip, e.g. "Next: carry on building; the next /audit covers your next step." / "Next: 3 findings to fix, answer above." / "Next: run /audit full before launch." When this audit was picked because FIRST_AUDIT was yes, and only if `bash H/auto.sh status` says off, add: "Tip: /audit setup makes this run by itself after each step and on every pull request." Quick and package-only audits (rule 10 in section 1) end with the Next: line too.
- PASS_WITH_NOTES / FAIL → list the findings, then plan the fixing and ask **one** question. **Do not change any code until the user answers.** Count the open findings this audit reported (with the NITs only if they'd be fixed too):
  - **8 or fewer:** one stage. Ask with AskUserQuestion: "Fix them now? Afterwards a separate auditor checks the fixes." Options: **Fix all (Recommended)**; **Blockers and fixes only, leave the nits** (only when there are NITs as well; the NITs are then marked accepted with `findings.sh set accepted <IDs> -- "left as nits"`, so later audits don't spend a review on them); **Not now**.
  - **More than 8:** split them into stages of at most 8, so each fix stays small and each check sharp: blockers first (security and data loss before the rest), then fixes grouped by part of the app in the order things depend on each other (database and data, then server and API, then pages and components), nits last. At most 5 stages in a round; anything beyond waits for the next `/audit`. Show the plan in one line, e.g. "1. Blockers (3) · 2. Database and API (7) · 3. Pages (6) · 4. Nits (5)", and ask: "Fix in <n> stages? Each stage is checked by a separate auditor before the next one starts." Options: **Fix in stages (Recommended)**; **Blockers and fixes only, leave the nits** (as above; the nits' stage is dropped); **Not now**.
  - the user can also type which ones to fix or leave. If AskUserQuestion isn't available, ask the same in one line and wait.
  - **Fixing** (any answer but Not now). The audit is finished and logged, so this is normal build work. Keep FROM = the audit's SNAPSHOT (the findings being fixed are tagged with it). For each stage in turn:
    1. **Restore point:** run `bash H/collect.sh --snapshot` and keep the hash it prints as this stage's START.
    2. **Fix only this stage's findings, the careful way.** Re-read the code at each location first (lines may have moved). Change only what the finding names, with the smallest change that stops the failure it describes. Don't rewrite, rename, reformat or tidy anything around it, and don't fix other things you notice (mention them in one line instead): extra changes are how fixes break working code. If you aren't confident a fix is right, or it needs a redesign or a decision only the user can make (a product choice, a key or account), skip it and leave it open; never guess.
    3. **Check** (if you skipped every finding in the stage, nothing changed: skip the check and go on to the next stage). Pick the check with `collect.sh --scope`: a recheck if RECHECK_READY starts with yes, otherwise a step audit, whatever CHANGE_KIND or FIRST_AUDIT say, so a separate auditor always checks the stage (never call `--recheck` directly here); after a UI check, run section 3d again; after a quick audit, run quick again. In a recheck, KNOWN FINDINGS is `bash H/findings.sh brief <RECHECK_OF> <this stage's IDs, without the skipped ones>`, so only this stage is judged; the rest are listed as left for later stages. Record it as in this section. Then, **before** running checkpoint.sh: if the check will be logged PASS, NOTES or FAIL, run `bash H/findings.sh carry <FROM> <the check's SNAPSHOT>` and set FROM to that SNAPSHOT, so every finding still open (later stages, skipped, not chosen) stays in the next recheck; if it will be logged PARTIAL or STOPPED, leave the tags as they are (section 3a and checkpoint.sh look after them). Then log it. Report it in one or two lines, e.g. "Stage 2 of 4 (database and API): 6 fixed and confirmed, 1 still open."
    4. **Then:**
       - All of the stage fixed and nothing new → go on to the next stage without asking.
       - Something still open, or a new FIX or NIT problem the fixes caused → fix those once more, the same careful way, and check again. Only one retry per stage; if it still isn't right, stop and ask the one question about what's left.
       - **The stage made things worse:** the check found a new BLOCKER caused by the fixes, or stopped with CHECKS_FAILED (a check that passed before the stage now fails) → stop and ask with AskUserQuestion: "Stage <n> made things worse: <what, in one line>. What now?" Options: **Undo stage <n> (Recommended)** ("puts the files it changed back as they were before it"); **Try to fix it** (the one retry, as above); **Keep it and stop**. Never undo unless the user picks it.
       - **Undo:** run `bash H/undo.sh <START> <the check's SNAPSHOT>` (with CHECKS_FAILED, the SNAPSHOT collect printed). Only if it prints a line starting with "UNDONE:" and exits 0: reopen this stage's findings the check marked fixed (`bash H/findings.sh set open <IDs>`), mark the findings this stage caused as gone (`bash H/findings.sh set fixed <IDs> -- "undone: the change that caused it was undone"`), and stop: say what's open again, where any files the stage added were moved, and that the next `/audit` checks the undo and starts a new round. If it says NOT UNDONE or PARTLY UNDONE, pass on its list of files, change no findings, and stop.
    5. **At the end** (or when stopping), one closing line: fixed and confirmed, still open, and skipped with why, e.g. "Skipped 2 that need a deeper look: [a3f9c] … (worth a session on a stronger model)". Skipped findings aren't asked about again this round.
  - If the session ends partway, nothing is lost: the next `/audit` rechecks what was fixed and offers the rest again.
  - **Not now / "later":** they stay open, and the next `/audit` checks them again (a recheck first; if there's new work too, it continues with a step audit in the same run).
- Findings the user decides to leave ("leave it", "ignore", "won't fix"): `bash H/findings.sh set accepted <IDs> -- "<their reason, in their words>"`, so they're never reported again. If that leaves a FAIL with nothing open, say that the next `/audit` reviews only what changed since and moves the checkpoint.

**Rule tips, not questions.** After recording, run `bash H/rules.sh suggest`: each line is a kind of finding seen twice or more that no rule covers yet. Only if this audit recorded a new finding of one of those kinds, draft a rule, with a "because …" reason taken from those findings, for the most frequent such kind (`bash H/findings.sh list all`) and end the report with one line: "Tip: this is the <n>th <kind> finding. Say 'add the rule' and every audit will check: <draft rule>". Don't wait for an answer. If the user later says to add it → `bash H/rules.sh add "<rule>"`; if they say never → `bash H/rules.sh decline <kind>`. After a full audit with no rules yet, the tip line is instead: "Tip: say 'draft rules' and I'll suggest 3–6 project rules from the plan and this audit" (add only the ones the user approves).

Never: edit code while an audit is running (fixing comes after it's logged, and only when the user says), or re-run an auditor to get a better verdict.

## 5. CI mode (the pull-request audit)

Only for the prompt of `.github/workflows/independent-audit.yml`: read `.github/audit/scripts/ci-mode.md` and follow it exactly.
