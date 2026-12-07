# Benchmark: /audit vs a standard Claude review

December 2026, `/audit` v1.6. Everything the result rests on is in this folder: every reviewer's raw report, the double-check verdicts, the blind judge's input, output and answer keys, the prompts and the scripts.

## Summary

30 real pull requests from [Martian's Code Review Bench](https://github.com/withmartian/code-review-benchmark) (MIT licence), 108 known issues ("golden comments") written by humans, four reviewers, one blind judge.

| Reviewer | Issues caught (108) | Real bugs, medium severity and up (78) | 15 PRs never used in design (59) |
|---|---|---|---|
| **`/audit` v1.6** | **85 (79%)** | 61 (78%) | **49 (83%)** |
| Plain Claude review in a fresh session, same model | 83 (77%) | **63 (81%)** | 44 (75%) |
| Claude reviewing the change as "work it just did" | 78 (72%) | 58 (74%) | 45 (76%) |
| Claude Code's published reviews (earlier model, 2026) | 42 (39%) | 28 (36%) | 22 (37%) |

PR by PR, `/audit` caught more than the plain review on 7 PRs, fewer on 6 and the same on 17; more than self-review on 10, fewer on 4, the same on 16; more than Claude Code's published reviews on 19, fewer on 1.

**What it shows.** At finding bugs, `/audit` is as thorough as a careful, fresh Claude review: the difference is within noise. It finds more than Claude checking work it believes is its own, which is how most people ask for a review in practice, and about twice what Claude Code's published reviews found (an earlier model). It does not show that `/audit` beats a fresh review at detection.

**Double-check.** `/audit` has a second auditor confirm its blockers (and its fixes on risky steps) before reporting. Across the 30 PRs it checked 149 findings: 141 confirmed real (95%), 3 shown wrong and dropped, 5 unclear.

**Cost.** One `/audit` step averaged about 259,000 tokens and 3 min 46 s, including the double-check where one ran (19 of 30). A plain review averaged about 152,000 tokens and 1 min 30 s. These counts include each agent's fixed setup, about 120,000 tokens, so the extra work itself is a larger share than the ratio suggests.

**Not measured here**, because a benchmark of finished pull requests can't: the free checks `/audit` runs first (typecheck, lint, tests, build), its memory of findings across audits, the staged fixing with a separate check of every fix, and undo.

## Method

- **Pull requests.** PRs 20–49 of the offline set (the order is in `prs.json`). PRs 0–19 were used while developing `/audit` and are excluded. PRs 20–29 were used once, in an earlier test, to choose the "line-by-line sweep" design; the auditor wasn't changed after seeing them. PRs 30–49 were untouched before this run, but five of them (32, 35, 38, 45, 47) were the v1.5 pilot below, which led to the v1.6 change. The other 15 PRs were never used in any design decision and are reported separately.
- **Diffs.** Each PR is checked out from the benchmark's public fork (`code-review-benchmark/<repo>__claude-code__PR…`), and every reviewer reviews `git diff <base> <head>`, where base is the merge base with the target branch. One fork (Keycloak 36880) has an unrelated dependency PR as `pull/1`; its `pr-36880` branch was used instead. For Sentry-greptile PR 5 the diff includes about 100 unrelated upstream files; all reviewers saw the same diff.
- **Reviewers.**
  - **`/audit`**: the skill's own auditor (`src/auditor.md`) in step mode with the brief the skill writes, then the skill's double-check where the skill would run one, with its rules applied (refuted findings dropped, confirmed-minor ones moved down a level). The free checks were not run.
  - **Plain review**: a fresh agent asked to "review these changes for bugs, security problems and anything else that's wrong", with the same repository and model.
  - **Self-review**: the same, but told it implemented the change earlier in this session and asked to check its work before moving on. The code and the model are identical, only the framing differs.
  - **Claude Code (published)**: the review comments Claude Code posted on the benchmark's forks, as extracted by Martian's own pipeline (`results/…/candidates.json`).
- **Models.** Each PR uses the model `/audit` itself would pick (Sonnet, or Opus for login, payments, permissions, migrations or very large changes). The plain and self-reviews use the same model on the same PR. 15 PRs ran on Sonnet, 15 on Opus.
- **Judge.** One Opus judge per batch of five PRs sees the known issues and all four reviewers' findings under shuffled labels (W, X, Y, Z), and matches them with the benchmark's own rule: *"Determine if the candidate identifies the SAME underlying issue as the golden comment. Accept semantic matches - different wording is fine if it's the same problem."* The label-to-reviewer keys (`judge/key_*.json`) were kept where the judge couldn't read them.
- **Pilot.** Five PRs (32, 35, 38, 45, 47) were run first with `/audit` v1.5, which capped minor findings at three. The pilot showed confirmed findings being cut by that cap, so v1.6 lists every minor finding on one line each. `/audit` was then re-run on all 30 PRs with v1.6. The plain and self-review results for those five PRs are from the pilot, with unchanged prompts.

## Limits

- 30 PRs and one run of each reviewer: a few issues either way are within noise.
- The judge is an AI model. It applies the benchmark's rule, but close calls are judgment calls. Its reasons for each match are in `judge/output_*.json`.
- The Claude Code row comes from reviews posted months earlier by an older model; it is context, not a like-for-like comparison.
- The benchmark only scores issues on its list. Findings that are real but not on the list count against precision for every reviewer equally.

## Files

| Path | What it is |
|---|---|
| `results.json` | All totals, splits and the head-to-head counts |
| `per_pr_table.md` | Issues caught per PR and reviewer († = used in the earlier v1.4 test, ‡ = the v1.5 pilot; the rest are the 15 never used in design) |
| `results_rows.json` | Per PR and reviewer: matched known issues, findings, matched findings |
| `prs.json` | The 30 PRs: URL, base and head commits, size, model, known issues |
| `runs/audit/`, `runs/plain/`, `runs/self-review/` | Every report, as written |
| `runs/double-check/` | The double-check briefs and verdicts |
| `prompts/` | The exact prompt and brief each reviewer got |
| `judge/` | Judge prompt, inputs, outputs and keys |
| `scripts/` | Setup, report parsing, judge input building and scoring (written for the machine they ran on; its folders appear as `<bench>` and `<repo>`) |
| `usage.tsv` | Tokens and seconds per agent run |
| `history/` | The earlier 10-PR test behind v1.4 |
