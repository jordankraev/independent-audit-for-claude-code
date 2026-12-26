#!/usr/bin/env bash
# Regression tests for /audit. One test per audit finding it fixes.
# Usage: bash tests/run.sh      (needs git, node, python3)
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
C="$HERE/src/collect.sh"; K="$HERE/src/checkpoint.sh"; FS="$HERE/src/findings.sh"; RS="$HERE/src/rules.sh"; GS="$HERE/src/guard.sh"; UI="$HERE/src/ui.mjs"
W="$(mktemp -d 2>/dev/null || mktemp -d -t audit-tests)"
trap 'rm -rf "$W"' EXIT
export GIT_CONFIG_GLOBAL="$W/gitconfig"   # isolate from the machine's own git config
unset AUDIT_BASE AUDIT_SKIP_BUILD AUDIT_TIMEOUT  # and from an /audit run that is testing this project
git config --global user.email t@example.com; git config --global user.name tester
git config --global init.defaultBranch main
PASS=0; FAILS=0; SKIPS=0

ok()   { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad()  { FAILS=$((FAILS + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       | /' | head -n 25; }
has()  { printf '%s\n' "$1" | grep -qE -- "$2"; }
repo() { rm -rf "$W/$1"; mkdir -p "$W/$1"; cd "$W/$1" && git init -q && echo base > base.txt && git add -A && git commit -qm init; }
commit() { git add -A && git commit -qm "${1:-step}"; }

echo "collect.sh / checkpoint.sh"

# A project that gitignores build output and .claude/ (most do).
repo ignored; printf 'dist/\n.claude/\nnode_modules/\n' > .gitignore; commit; mkdir -p dist; echo built > dist/x.js; echo a > a.js
o="$(bash "$C")"
has "$o" "A	a.js" && ! has "$o" "SNAPSHOT_FAILED" && ok "works when dist/ and .claude/ are gitignored" || bad "gitignored folders" "$o"

# Finding: non-ASCII file names were dropped from scope and scans.
repo cyr; printf 'x\n// TODO: later\n' > "кирилица.js"
o="$(bash "$C")"
has "$o" "кирилица.js:2: // TODO" && has "$o" "A	кирилица.js" && ok "non-ASCII file names are scanned" || bad "non-ASCII file names" "$o"

# Finding: user git config (colour, no prefix, external diff) broke the secret scan.
repo cfg; git config color.ui always; git config diff.noprefix true; git config diff.external /bin/false
mkdir -p src; echo 'password = "supersecretvalue123"' > src/app.js; git add -A  # audit:allow-secret
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 1" && has "$o" "src/app.js:1" && ok "secret found despite colour/noprefix/external diff" || bad "git config hardening" "$o"
has "$o" "supersecretvalue123" && bad "secret value printed" "$o" || ok "secret value is never printed"

# Finding: a file audited while untracked was re-reviewed after being committed unchanged.
repo untr; echo 'export const a = 1' > new.js
bash "$C" >/dev/null; bash "$K" PASS "step 1" >/dev/null; commit
o="$(bash "$C")"
has "$o" "NOTHING_TO_AUDIT" && ok "committed-unchanged file isn't re-reviewed" || bad "untracked then committed" "$o"

# Finding: edits made during the audit were marked as audited.
repo race; echo one > a.js
bash "$C" >/dev/null; echo "late edit" > b.js; bash "$K" PASS "step" >/dev/null
o="$(bash "$C")"
has "$o" "A	b.js" && ! has "$o" "a.js" && ok "edits made during the audit stay unaudited" || bad "snapshot timing" "$o"

# Finding: checks could hang forever (no timeout on macOS, stdin inherited).
repo hang
echo '{"name":"x","scripts":{"lint":"node -e \"process.stdin.on(\\\"data\\\",()=>{});process.stdin.resume()\"","test":"node -e \"setInterval(()=>{},1000)\""}}' > package.json
echo 'x' > a.js
start=$(date +%s); o="$(AUDIT_TIMEOUT=3 bash "$C")"; secs=$(( $(date +%s) - start ))
[ "$secs" -lt 20 ] && has "$o" "lint: PASS" && has "$o" "test: FAIL \(stopped after 3s" \
  && ok "stdin closed and hung check stopped (${secs}s)" || bad "timeouts (${secs}s)" "$o"
sleep 1
if ps -eo args | grep -v grep | grep -q 'setInterval(()=>{},1000)'; then bad "hung check left a process running"; else ok "nothing left running after a timeout"; fi

# Finding: one checkpoint shared by all worktrees and branches gave reversed diffs.
# Both worktrees sit on the same commit, so only worktree-local refs keep them apart.
repo wt; echo a > a.js; commit "a"; git checkout -q --detach
git worktree add -q --detach "$W/wtB" HEAD 2>/dev/null
echo x > x.js; bash "$C" >/dev/null; bash "$K" PASS "A" >/dev/null
cd "$W/wtB"; echo b > b.js
o="$(bash "$C")"
has "$o" "A	b.js" && ! has "$o" "x.js" && ok "worktrees on the same commit keep separate checkpoints" || bad "worktree isolation" "$o"

# Work audited before its first commit on branch A must not show up on branch B.
repo br; git checkout -q -b A; echo fa > featA.js; bash "$C" >/dev/null; bash "$K" PASS "A" >/dev/null; commit "featA"
git checkout -q main; git checkout -q -b B; echo fb > featB.js
o="$(bash "$C")"
has "$o" "A	featB.js" && ! has "$o" "featA.js" && ok "a new branch doesn't reuse another branch's checkpoint" || bad "branch switch" "$o"

# Finding: in a fresh clone (browser session) the checkpoint was lost; only HEAD~1 was reviewed.
# Usual flow: the step is committed, then audited, then the log is committed.
repo origin; echo s1 > s1.js; commit "step 1"; bash "$C" >/dev/null; bash "$K" PASS "step 1" >/dev/null; commit "log"
echo s2a > s2a.js; commit "step 2 part a"; echo s2b > s2b.js; commit "step 2 part b"
git clone -q "$W/origin" "$W/clone" && cd "$W/clone"
o="$(bash "$C")"
has "$o" "s2a.js" && has "$o" "s2b.js" && ! has "$o" "s1.js" && has "$o" "last audit in .claude/audit-log.md" \
  && ok "fresh clone finds the last audit from the log" || bad "browser fallback" "$o"
# Audited before committing: a fresh clone can only start from the commit before
# the audit, so it reviews that step again (more review, never less).
repo origin2; echo s1 > s1.js; bash "$C" >/dev/null; bash "$K" PASS "step 1" >/dev/null; commit "step 1 + log"
echo s2a > s2a.js; commit "a"; echo s2b > s2b.js; commit "b"
git clone -q "$W/origin2" "$W/clone2" && cd "$W/clone2"
o="$(bash "$C")"
has "$o" "s2a.js" && has "$o" "s2b.js" && ok "audit-before-commit: fresh clone still covers every later commit" || bad "browser fallback 2" "$o"
o="$(AUDIT_BASE=HEAD~1 bash "$C")"
has "$o" "s2b.js" && ! has "$o" "s2a.js" && ok "AUDIT_BASE overrides the starting point" || bad "AUDIT_BASE" "$o"

# A placeholder word elsewhere on the line doesn't hide a real secret.
repo mixed; echo 'const k = "sk-abcdefghijklmnopqrstuvwx1234" // see example.md' > m.js  # audit:allow-secret
echo 'const p = "your_api_key_here_please"' > p.js
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 1" && has "$o" "m.js:1" && ok "a placeholder word nearby doesn't hide a real key" || bad "mixed line" "$o"

# Re-audit: secrets were missed when the file path matched a placeholder word,
# or when a hardcoded fallback sat next to process.env.
repo paths; mkdir -p src examples
echo 'const t = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"' > src/env.ts  # audit:allow-secret
echo 'const k = "sk-abcdefghijklmnopqrstuvwx1234"' > examples/demo.js  # audit:allow-secret
echo 'const key = process.env.KEY || "sk-zyxwvutsrqponmlkjihgfe9876"' > src/fallback.js  # audit:allow-secret
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 3" && ok "secrets found whatever the path, and next to process.env" || bad "placeholder on path" "$o"

# Finding: old failing checks made every step FAIL forever.
repo known; echo '{"name":"x","scripts":{"lint":"node -e \"process.exit(1)\"","test":"node -e 0"}}' > package.json; commit
echo a > a.js; o="$(bash "$C")"
has "$o" "CHECKS_FAILED: lint" && has "$o" "BASELINE: none" && ok "first audit with a failing check asks (no baseline)" || bad "first failing" "$o"
bash "$K" NOTES "continued; lint known" >/dev/null
echo b > b.js; o="$(bash "$C")"
has "$o" "KNOWN_FAILING: lint" && has "$o" "STATUS: READY_FOR_REVIEW" && ok "already-failing check doesn't block the next step" || bad "known failing" "$o"
echo '{"name":"x","scripts":{"lint":"node -e \"process.exit(1)\"","test":"node -e \"process.exit(1)\""}}' > package.json
o="$(bash "$C")"
has "$o" "CHECKS_FAILED: test" && has "$o" "BASELINE: known" && has "$o" "STATUS: CHECKS_FAILED" && ok "newly broken check still fails" || bad "new failure" "$o"

# A line marked audit:allow-secret is skipped (test fixtures, patterns).
repo allow; printf 'const k = "sk-abcdefghijklmnopqrstuvwxyz123456" // audit:allow-secret\n' > fx.js
o="$(bash "$C")"; has "$o" "SECRETS_FLAGGED: 0" && ok "audit:allow-secret opts a line out" || bad "allow marker" "$o"

# Finding: a committed .env with public values was a permanent blocker.
repo envcfg; printf 'AUTH_PROVIDER=github\nKEYCLOAK_REALM=company\nCACHE_KEY_PREFIX=myapp-prod\nGIT_SHA=0123456789abcdef0123456789abcdef01234567\nSUPABASE_ANON_KEY=eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoiYW5vbiJ9.x\nREDIS_URL=redis://:S3cr3tPassw0rd@cache:6379\n' > .env  # audit:allow-secret
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 1" && has "$o" ".env:6" && ok "plain config and anon keys pass; a password in redis://:pw@ is caught" || bad "env config" "$o"

repo envpub; printf 'VITE_API_URL=https://api.example.org\nNEXT_PUBLIC_SITE=https://site.example.org\n' > .env.production
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 0" && has "$o" "ENV_FILES: 1" && ok "env file with public values is a note, not a blocker" || bad "public env" "$o"
bash "$K" NOTES "env ok" >/dev/null; commit; echo x > x.js; o="$(bash "$C")"
has "$o" "ENV_FILES: 0" && ok "an unchanged env file isn't reported again" || bad "env nagging" "$o"
repo envsec
printf 'NODE_ENV=production\nPORT=3000\nSUPABASE_URL=https://abc.supabase.co\nSUPABASE_SERVICE_ROLE_KEY=eyJhbGciOiJIUzI1NiJ9.abc.def\nDATABASE_URL=postgres://admin:hunter2pass@db.host/app\nOPENAI_KEY=sk-proj-abcdefghijklmnopqrstuv\nSTRIPE_PUBLISHABLE_KEY=pk_live_abc123def456\nAPI_SECRET=your_secret_here\n' > .env  # audit:allow-secret
o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 3" && has "$o" ".env:4" && has "$o" ".env:5" && has "$o" ".env:6" \
  && ok "env secrets flagged (service key, DB password, API key); config and public values not" || bad "env secret" "$o"

# Re-audit: interrupting collect.sh left its checks running.
repo intr; echo '{"name":"x","scripts":{"test":"node -e \"setInterval(()=>{},1000)\""}}' > package.json; echo a > a.js
( AUDIT_TIMEOUT=60 bash "$C" >/dev/null 2>&1 ) & cpid=$!
i=0; until ps -eo args | grep -v grep | grep -q 'setInterval(()=>{},1000)' || [ $i -ge 50 ]; do sleep 0.2; i=$((i + 1)); done
[ $i -lt 50 ] || bad "interrupt test: check never started"
kill -TERM "$cpid" 2>/dev/null; wait "$cpid" 2>/dev/null; sleep 2
if ps -eo args | grep -v grep | grep -q 'setInterval(()=>{},1000)'; then bad "interrupted audit left a check running"; else ok "interrupting the audit stops its checks"; fi

# Branch "feature" then "feature/login": checkpoints must not clash.
repo slash; git checkout -q -b feature; echo f > f.js; bash "$C" >/dev/null; bash "$K" PASS "f" >/dev/null
git checkout -q main; git branch -q -D feature; git checkout -q -b feature/login; echo l > l.js; bash "$C" >/dev/null
o="$(bash "$K" PASS "login" 2>&1)"; has "$o" "Checkpoint moved" && ok "branch names with / save their own checkpoint" || bad "branch ref clash" "$o"

# Re-audit: checkpoint called by a relative path from a subfolder; broken pending file.
repo rel; mkdir -p sub; cp "$C" "$K" sub/; cd sub; echo a > a.js
o="$(bash ./checkpoint.sh ACCEPT "rel" 2>&1)"; has "$o" "Checkpoint moved" && ok "checkpoint works from a relative path in a subfolder" || bad "relative path" "$o"
cd ..; echo "snap=" > "$(git rev-parse --git-path audit-pending)"; n="$(wc -l < .claude/audit-log.md)"
o="$(bash "$K" PASS "x" 2>&1)"
has "$o" "Nothing was logged" && [ "$(wc -l < .claude/audit-log.md)" = "$n" ] && ok "a broken saved snapshot logs nothing" || bad "pending validation" "$o"

# Finding: quick mode moved the checkpoint past unreviewed code.
repo quick; echo q > q.js; bash "$C" >/dev/null; bash "$K" QUICK "PASS: tweak" >/dev/null
o="$(bash "$C")"
has "$o" "A	q.js" && ok "quick doesn't move the checkpoint" || bad "quick" "$o"

# Finding: accept ran every check just to read STATUS.
repo accept; echo '{"name":"x","scripts":{"test":"node -e \"require(\\\"fs\\\").writeFileSync(\\\"RAN\\\",\\\"1\\\")\""}}' > package.json; commit
echo a > a.js; bash "$K" ACCEPT "skip" >/dev/null
[ ! -f RAN ] && has "$(bash "$C")" "NOTHING_TO_AUDIT" && ok "accept moves the checkpoint without running checks" || bad "accept"

# Nits: binary files inflated SIZE; long lists were cut without saying so.
repo bin; head -c 200000 /dev/urandom > data.sqlite; echo 'x' > a.js
o="$(bash "$C")"
has "$o" "SIZE: SMALL \(1 lines, 2 files\)" && ok "binary files don't inflate the size" || bad "binary size" "$o"
repo many; i=0; while [ $i -lt 95 ]; do echo $i > "f$i.js"; i=$((i + 1)); done
o="$(bash "$C")"
has "$o" "\+15 more" && ok "long file lists say how many were left out" || bad "truncation" "$o"

# Menu size hint: --scope needs no checks and works with no commits.
rm -rf "$W/empty"; mkdir -p "$W/empty"; cd "$W/empty"; git init -q; echo '{"scripts":{"test":"exit 1"}}' > package.json; echo a > a.js
o="$(bash "$C" --scope)"
has "$o" "^SIZE: SMALL" && ! has "$o" "FREE CHECKS" && ok "--scope works in a repo with no commits, no checks run" || bad "--scope" "$o"

# Log line can't be broken by a summary.
repo logsum; echo a > a.js; bash "$C" >/dev/null; bash "$K" PASS "$(printf 'two\nlines --> <!-- x')" >/dev/null
[ "$(grep -c '<!-- audit ' .claude/audit-log.md)" = 1 ] && [ "$(wc -l < .claude/audit-log.md | tr -d ' ')" = 5 ] && ok "summary can't break the log format" || bad "log sanitising" "$(cat .claude/audit-log.md)"

echo "findings.sh / recheck"

# Findings are added with IDs, deduplicated, and cleaned of pipes, backticks and newlines.
repo fnd; mkdir -p sub; cd sub
o="$(printf 'BLOCKER|Auth Check|src/api/b.ts:42|No ownership | check on `id`\nfix|input-validation|src/f.ts:3|Email not validated\nNIT|leftover|src/x.js:1|console.log left in\nBAD|x|y|z\n' | bash "$FS" add 2>&1)"
F="$W/fnd/.claude/audit-findings.md"
[ "$(grep -c '^- \[ \] ' "$F")" = 3 ] && has "$o" "skipped \(severity" && grep -q '| auth-check | src/api/b.ts:42 | No ownership / check on id |' "$F" \
  && ok "findings added from a subfolder, cleaned, bad severity skipped" || bad "findings add" "$o$(cat "$F")"
o="$(printf 'FIX|input-validation|src/f.ts:3|Email not validated\n' | bash "$FS" add)"
has "$o" "already open" && [ "$(grep -c '^- \[ \] ' "$F")" = 3 ] && ok "the same open finding isn't added twice" || bad "findings dedupe" "$o"
B="$(grep 'BLOCKER' "$F" | sed 's/^- \[ \] \([0-9a-f]*\) .*/\1/')"; N="$(grep '| NIT |' "$F" | sed 's/^- \[ \] \([0-9a-f]*\) .*/\1/')"
bash "$FS" set accepted "$N" -- "fine for now" >/dev/null; bash "$FS" set fixed "$B" >/dev/null
grep -q "^- \[~\] $N .*accepted .*: fine for now$" "$F" && grep -q "^- \[x\] $B .* | fixed " "$F" \
  && [ "$(bash "$FS" count open)" = 1 ] && [ "$(bash "$FS" count blockers)" = 0 ] \
  && ok "set accepted/fixed updates the line and the counts" || bad "findings set" "$(cat "$F")"
o="$(bash "$FS" set fixed fffff 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "No finding with ID fffff" && ok "an unknown ID is reported, not ignored" || bad "unknown id" "$o"
o="$(bash "$FS" brief)"
has "$o" "^OPEN FINDINGS \(1\)" && has "$o" "^ACCEPTED \(1\)" && has "$o" "fine for now" && ! has "$o" "$B" \
  && ok "brief lists open and accepted, not fixed" || bad "findings brief" "$o"
bash "$FS" set open "$B" >/dev/null; grep -q "^- \[ \] $B .*| found [0-9-]*$" "$F" && [ "$(bash "$FS" repeats auth-check)" = 1 ] \
  && ok "a finding can be reopened; repeats counts by kind" || bad "reopen/repeats" "$(cat "$F")"
cd "$W/fnd"; echo x > code.js; o="$(bash "$C")"
has "$o" "OPEN_FINDINGS: 2 \(1 blockers\)" && ! has "$o" "audit-findings.md" && ok "collect reports open findings and doesn't audit the findings file" || bad "collect open findings" "$o"

# After a merge, a finding listed twice keeps its decided status.
cd "$W/fnd"; L="$(grep '| NIT |' "$F" | head -n 1)"; printf '%s\n' "$L" | sed 's/^- \[~\]/- [ ]/; s/ | accepted .*//' >> "$F"
printf 'FIX|x|zz.js:1|trigger a write\n' | bash "$FS" add >/dev/null
[ "$(grep -c "$(printf '%s' "$L" | cut -c7-11)" "$F")" = 1 ] && grep -qF -- "$L" "$F" && ok "duplicate finding lines after a merge are folded, keeping the decided one" || bad "findings dedupe merge" "$(cat "$F")"

# Findings: tagged with their audit; accepted ones aren't re-added; bad filters are refused.
cd "$W/fnd"
o="$(printf 'BLOCKER|secret|cfg.js:3|Possible secret\n' | AUDIT_SNAP=abcdef1234567 bash "$FS" add)"
SID="${o%% *}"; grep -q "^- \[ \] $SID .*| found [0-9-]* @abcdef1$" "$F" && ok "findings are tagged with the audit's snapshot" || bad "findings tag" "$(cat "$F")"
bash "$FS" set accepted "$SID" -- "test fixture" >/dev/null
o="$(printf 'BLOCKER|secret|cfg.js:3|Possible secret (flagged again)\n' | bash "$FS" add)"
has "$o" "accepted earlier - not added" && [ "$(grep -c 'cfg.js:3' "$F")" = 1 ] && ok "a finding accepted at that place isn't added again" || bad "accepted repeat" "$o"
o="$(bash "$FS" list bogus 2>&1)"; rc=$?; [ $rc -ne 0 ] && has "$o" "Usage" && ok "an unknown list filter shows usage" || bad "list filter" "$o"
o="$(bash "$FS" count blocker 2>&1)"; rc=$?; [ $rc -ne 0 ] && has "$o" "Usage" && ok "an unknown count filter shows usage" || bad "count filter" "$o"

# Recheck: only after a reviewed audit whose findings are still open; reviews only the fixes.
repo rck; echo one > a.js; bash "$C" >/dev/null; bash "$K" PASS "s1" >/dev/null
echo two > step2.js; o="$(bash "$C")"; SN="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'BLOCKER|auth-check|step2.js:1|No check\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL "blocker" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: yes \(1 open" && ok "the menu knows a recheck is ready" || bad "recheck ready" "$o"
# A recheck that found new work: picking automatically runs a step audit next; an explicit recheck still starts from the same audit.
repo rck5; echo one > a.js; bash "$C" >/dev/null; bash "$K" PASS "s1" >/dev/null
echo two > step2.js; o="$(bash "$C")"; SN5="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'BLOCKER|auth-check|step2.js:1|No check\n' | AUDIT_SNAP="$SN5" bash "$FS" add >/dev/null; bash "$K" FAIL "blocker" >/dev/null
echo new > feature.js; bash "$C" --recheck >/dev/null; bash "$K" PARTIAL "recheck: FAIL: new work found" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: no \(the last recheck found work" && ok "after a recheck that found new work, /audit picks a step audit" || bad "auto after partial recheck" "$o"
o="$(bash "$C" --recheck)"; has "$o" "RECHECK_OF: $SN5" && ok "an explicit recheck after that still starts from the same audit" || bad "explicit recheck after partial" "$o"
# After a recheck logged PARTIAL, a later step audit takes over its open findings, so the next recheck checks them.
repo rck6; echo one > a.js; bash "$C" >/dev/null; bash "$K" PASS "s1" >/dev/null
echo two > step2.js; o="$(bash "$C")"; SA="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
o="$(printf 'BLOCKER|auth-check|step2.js:1|No check\n' | AUDIT_SNAP="$SA" bash "$FS" add)"; BID="${o%% *}"
printf 'NIT|other|a.js:1|Old one left for later\n' | AUDIT_SNAP=1111111 bash "$FS" add >/dev/null
bash "$K" FAIL "blocker" >/dev/null
echo new > feature.js; bash "$C" --recheck >/dev/null; bash "$K" PARTIAL "recheck: FAIL: new work found" >/dev/null
o="$(bash "$C")"; SS="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"; bash "$K" FAIL "step: new work" >/dev/null
grep -q "$BID .*@$(printf '%s' "$SS" | cut -c1-7)\$" .claude/audit-findings.md && grep -q "Old one left for later.* @1111111\$" .claude/audit-findings.md \
  && ok "a step audit after a partial recheck takes over its open findings (and only those)" || bad "carry findings" "$(cat .claude/audit-findings.md)"
echo fix > fix2.js; o="$(bash "$C" --recheck)"; o="$(bash "$FS" brief "$(printf '%s\n' "$o" | sed -n 's/^RECHECK_OF: //p')")"
printf '%s\n' "$o" | sed -n '/^TO RECHECK/,/^OTHER/p' | grep -q "No check" && ok "the next recheck then checks that blocker" || bad "carry then recheck" "$o"
bash "$K" STOPPED "recheck: aborted" >/dev/null
# Without a recheck in between, a step audit leaves earlier findings' tags alone.
repo rck7; echo one > a.js; o="$(bash "$C")"; SA="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'FIX|other|a.js:1|Left for later\n' | AUDIT_SNAP="$SA" bash "$FS" add >/dev/null; bash "$K" FAIL "s1" >/dev/null
echo two > b.js; bash "$C" >/dev/null; bash "$K" PASS "s2" >/dev/null
grep -q "Left for later.* @$(printf '%s' "$SA" | cut -c1-7)\$" .claude/audit-findings.md && ok "a step audit with no recheck before it doesn't retag older findings" || bad "no carry without recheck" "$(cat .claude/audit-findings.md)"
cd "$W/rck"
echo fixed > fix.js
o="$(bash "$C" --recheck)"
has "$o" "A	fix.js" && ! has "$o" "step2.js" && has "$o" "MODE: recheck" && has "$o" "RECHECK_OF: $SN" \
  && ok "recheck covers only the fixes since a FAIL audit" || bad "recheck scope" "$o"
o="$(bash "$FS" brief "$SN")"; has "$o" "^TO RECHECK" && has "$o" "No check" && has "$o" "OTHER OPEN FINDINGS \(0\)" && ok "the recheck brief lists that audit's findings apart" || bad "recheck brief" "$o"
o="$(bash "$C")"; has "$o" "step2.js" && has "$o" "fix.js" && ok "a step audit after a FAIL still covers the whole step" || bad "step after fail" "$o"
bash "$C" --recheck >/dev/null; bash "$K" PASS "recheck: fixed" >/dev/null
o="$(bash "$C")"; has "$o" "NOTHING_TO_AUDIT" && ok "a passed recheck moves the checkpoint" || bad "recheck checkpoint" "$o"
# A step that stopped before review blocks a recheck (the audit's own blocker).
repo rck3; echo one > a.js; o="$(bash "$C")"; SN="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'FIX|input-validation|a.js:1|Old finding left for later\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" NOTES "s1" >/dev/null
echo two > step2.js; bash "$C" >/dev/null; bash "$K" STOPPED "tests broke" >/dev/null; echo fix > testfix.js
o="$(bash "$C" --recheck)"
has "$o" "STATUS: NOTHING_TO_RECHECK" && has "$o" "stopped before any review" && ok "no recheck after an audit that stopped before review" || bad "recheck after stopped" "$o"
o="$(bash "$C")"; has "$o" "step2.js" && ok "STOPPED leaves the checkpoint, so the step audit covers the whole step" || bad "stopped checkpoint" "$o"
# Old open findings alone don't make a recheck ready.
repo rck4; echo one > a.js; bash "$C" >/dev/null; printf 'FIX|x|a.js:1|older\n' | AUDIT_SNAP=0000000aaaa bash "$FS" add >/dev/null; bash "$K" PASS "s1" >/dev/null
echo new > b.js; o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: no \(no open findings from the last audit\)" && ok "findings from older audits don't make a recheck ready" || bad "recheck old findings" "$o"
# PARTIAL (a recheck that found new work) doesn't move the checkpoint.
repo rck5; echo one > a.js; bash "$C" >/dev/null; bash "$K" PASS s >/dev/null; echo two > b.js; bash "$C" >/dev/null; o="$(bash "$K" PARTIAL "new work")"
has "$o" "Checkpoint not moved" && has "$(bash "$C")" "b.js" && ok "PARTIAL logs without moving the checkpoint" || bad "partial" "$o"
# A fresh clone has no snapshots: recheck falls back to the commit recorded in the log.
repo rck2; echo one > a.js; commit; o="$(bash "$C")"; SN="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'BLOCKER|x|a.js:1|bad\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL "blocker" >/dev/null; commit "log"
echo fix > fix.js; commit "fix"
git clone -q "$W/rck2" "$W/rck2c" && cd "$W/rck2c"
o="$(bash "$C" --recheck)"
has "$o" "fix.js" && has "$o" "recheck - only" && ! has "$o" "	a.js" && ok "recheck works in a fresh clone from the log" || bad "recheck clone" "$o"
# Gitignored .claude/: the warning covers the findings file too.
repo ign2; echo ".claude/" > .gitignore; commit; echo a > a.js; bash "$C" >/dev/null; o="$(bash "$K" PASS s)"
has "$o" "gitignored: .claude/audit-log.md .claude/audit-findings.md .claude/audit-rules.md" && has "$o" "!.claude/audit-\*.md" && ok "gitignore warning names every audit file" || bad "ignore warning" "$o"
printf '.claude/*\n!.claude/audit-*.md\n' > .gitignore; echo b > b.js; bash "$C" >/dev/null; o="$(bash "$K" PASS s)"
! has "$o" "gitignored" && ok "the advised .gitignore lines work" || bad "ignore advice" "$o"

# Second audit: fix -> recheck -> fix -> recheck keeps working; 1.1 findings (no tag) count.
repo rck6; echo one > a.js; o="$(bash "$C")"; SN="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
ID6="$(printf 'BLOCKER|x|a.js:1|bad\n' | AUDIT_SNAP="$SN" bash "$FS" add | cut -d' ' -f1)"; bash "$K" FAIL "blocker" >/dev/null
echo try1 > fix.js; o="$(bash "$C" --recheck)"; SN2="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
bash "$FS" retag "$SN2" "$ID6" >/dev/null; bash "$K" FAIL "recheck: still open" >/dev/null
echo try2 > fix.js; o="$(bash "$C" --recheck)"
has "$o" "MODE: recheck" && ! has "$o" "NOTHING_TO_RECHECK" && has "$(bash "$FS" brief "$SN2")" "TO RECHECK.*" && has "$(bash "$FS" brief "$SN2")" "  $ID6 " \
  && ok "a second recheck after a still-open finding works" || bad "repeat recheck" "$o"
bash "$K" STOPPED "recheck: tests broke" >/dev/null; echo try3 > fix.js
o="$(bash "$C" --recheck)"; has "$o" "MODE: recheck" && ok "a recheck that stopped doesn't block the next recheck" || bad "stopped recheck" "$o"
repo rck7; echo one > a.js; bash "$C" >/dev/null; bash "$K" FAIL "1.1 audit" >/dev/null; mkdir -p .claude
printf '%s\n' '- [ ] abc12 | FIX | x | a.js:1 | from 1.1 | found 2026-11-01' >> .claude/audit-findings.md
echo fix > fix.js; o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: yes \(1 open" && has "$(bash "$FS" brief deadbee)" "TO RECHECK.*" && has "$(bash "$FS" brief deadbee | sed -n '2p')" "abc12" \
  && ok "findings from 1.1 (no tag) can be rechecked" || bad "untagged recheck" "$o"
# Accepted: a different problem at the same place is still recorded.
cd "$W/fnd"; printf 'NIT|input-validation|src/form.ts:10|trim input\n' | bash "$FS" add >/dev/null
AID="$(grep 'trim input' "$F" | sed 's/^- \[ \] \([0-9a-f]*\) .*/\1/')"; bash "$FS" set accepted "$AID" >/dev/null
o="$(printf 'BLOCKER|input-validation|src/form.ts:10|SQL injection through the name field\n' | bash "$FS" add)"
! has "$o" "accepted earlier" && grep -q "SQL injection" "$F" && ok "accepting one finding doesn't hide a different one at the same place" || bad "accepted scope" "$o"
# Supabase project id from a gitignored env file.
repo supa2; echo '.env' > .gitignore; echo '{"dependencies":{"@supabase/supabase-js":"2"}}' > package.json
echo 'SUPABASE_URL=https://zyxwvutsrqponmlkjihg.supabase.co' > .env; mkdir -p supabase/migrations; echo 'select 1;' > supabase/migrations/1.sql
o="$(bash "$C")"; has "$o" "SUPABASE: project zyxwvutsrqponmlkjihg, schema changed: yes" && ok "Supabase project found in a gitignored .env" || bad "supabase env" "$o"

echo "rules.sh"

repo rls; mkdir -p sub; cd sub
o="$(bash "$RS" add "no kind" 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "starts with its kind" && ok "a rule without a kind is refused" || bad "rule format" "$o"
bash "$RS" add "[Auth Check] Every API route checks the signed-in user owns the record. (BLOCKER)" >/dev/null
bash "$RS" add "[money] Money is stored as whole pence" >/dev/null
o="$(bash "$RS" add "[money] Money is stored as whole pence")"
R="$W/rls/.claude/audit-rules.md"
[ "$(bash "$RS" count)" = 2 ] && has "$o" "already there" && grep -qxF -- "- [auth-check] Every API route checks the signed-in user owns the record. (BLOCKER)" "$R" \
  && grep -qxF -- "- [money] Money is stored as whole pence (FIX)" "$R" && ok "rules added from a subfolder; kind cleaned, FIX by default, no duplicates" || bad "rules add" "$(cat "$R")"
o="$(bash "$RS" brief)"; has "$o" "^PROJECT RULES \(2\)" && has "$o" "  2. \[money\]" && ok "brief numbers the rules" || bad "rules brief" "$o"
printf 'FIX|input-validation|a:1|x\nFIX|input-validation|b:2|y\nFIX|auth-check|c:3|z\nFIX|auth-check|d:4|w\nNIT|leftover|e:1|l\nNIT|leftover|f:1|m\nFIX|money|g:1|n\n' | bash "$FS" add >/dev/null
o="$(bash "$RS" suggest)"
[ "$o" = "input-validation 2" ] && ok "suggest: repeated kinds only, not covered by a rule, not leftovers" || bad "rules suggest" "$o"
bash "$RS" decline input-validation >/dev/null; o="$(bash "$RS" suggest)"
[ -z "$o" ] && ok "a declined kind isn't suggested again" || bad "rules decline" "$o"
o="$(bash "$RS" remove 3 2>&1)"; rc=$?; [ $rc -ne 0 ] && has "$o" "no rule 3" && ok "removing a rule that doesn't exist is refused" || bad "remove range" "$o"
bash "$RS" remove 1 >/dev/null
[ "$(bash "$RS" count)" = 1 ] && grep -q "declined: input-validation" "$R" && ! grep -q "auth-check" "$R" && ok "remove deletes only that rule" || bad "rules remove" "$(cat "$R")"
cd "$W/rls"; echo x > code.js; o="$(bash "$C")"
has "$o" "RULES: 1" && ! has "$o" "audit-rules.md" && ok "collect counts rules and doesn't audit the rules file" || bad "collect rules" "$o"

echo "stack checks"

# Stub npm: audit prints a report (or an error when NPM_FAIL is set).
mkdir -p "$W/bin"; cat > "$W/bin/npm" <<'EOF'
#!/bin/sh
[ "$1" = audit ] || exit 0
if [ -n "${NPM_FAIL:-}" ]; then echo '{"error":{"code":"ENOTFOUND","summary":"offline"}}'; exit 1; fi
echo '{"auditReportVersion":2,"vulnerabilities":{"lodash":{"severity":"critical"},"axios":{"severity":"high"},"tiny":{"severity":"moderate"}},"metadata":{"vulnerabilities":{"info":0,"low":0,"moderate":1,"high":1,"critical":1,"total":3}}}'
exit 1
EOF
chmod +x "$W/bin/npm"
repo stk; echo '{"name":"x","dependencies":{"@supabase/supabase-js":"2"}}' > package.json; echo '{}' > package-lock.json
o="$(PATH="$W/bin:$PATH" bash "$C")"
has "$o" "DEPENDENCIES: 1 critical, 1 high \(lodash, axios\)" && ! has "$o" "tiny" && ok "vulnerable production packages reported when package files change" || bad "deps" "$o"
o="$(NPM_FAIL=1 PATH="$W/bin:$PATH" bash "$C")"
has "$o" "DEPENDENCIES: skipped \(npm audit failed" && has "$o" "STATUS: READY_FOR_REVIEW" && ok "an offline dependency check is skipped, not failed" || bad "deps offline" "$o"
commit; bash "$C" >/dev/null; bash "$K" PASS "s" >/dev/null; echo y > other.js
o="$(PATH="$W/bin:$PATH" bash "$C")"; has "$o" "DEPENDENCIES: -" && ok "dependencies aren't checked when package files didn't change" || bad "deps unchanged" "$o"
o="$(AUDIT_DEPS=1 PATH="$W/bin:$PATH" bash "$C")"; has "$o" "DEPENDENCIES: 1 critical" && ok "AUDIT_DEPS=1 (deep) checks them anyway" || bad "deps deep" "$o"
mkdir -p supabase/migrations; echo 'create table t(id int);' > supabase/migrations/001.sql
echo 'export const url = "https://abcdefghijklmnopqrst.supabase.co"' > db.js
o="$(bash "$C")"; has "$o" "SUPABASE: project abcdefghijklmnopqrst, schema changed: yes" && ok "Supabase project and schema change detected" || bad "supabase" "$o"
repo cf; mkdir -p api; printf 'name = "w"\ncompatibility_date = "2020-01-01"\n' > wrangler.toml; printf '{ "name": "w" }\n' > api/wrangler.jsonc
o="$(bash "$C")"
has "$o" "CLOUDFLARE: api/wrangler.jsonc: no compatibility_date; wrangler.toml: compatibility_date 2020-01-01 is over a year old$" && ok "Cloudflare config: old or missing compatibility_date" || bad "cloudflare" "$o"
printf 'name = "w"\ncompatibility_date = "%s"\n' "$(date +%Y-%m-%d)" > wrangler.toml; rm -r api
o="$(bash "$C")"; has "$o" "CLOUDFLARE: ok" && ok "a current Cloudflare config passes" || bad "cloudflare ok" "$o"
repo plain; echo a > a.js; o="$(bash "$C")"
has "$o" "DEPENDENCIES: -" && has "$o" "SUPABASE: -" && has "$o" "CLOUDFLARE: -" && ok "stack checks are skipped where they don't apply" || bad "stack n/a" "$o"

echo "full audit fixes (collect / checkpoint)"
# A key inside a leftover console.log is never printed.
KEY="sk-proj-$(printf 'A%.0s' $(seq 1 30))"
repo fa1; echo "console.log(\"key $KEY\")" > a.js; o="$(bash "$C")"
! has "$o" "$KEY" && has "$o" "a.js:1: \(line not shown" && has "$o" "SECRETS_FLAGGED: 1" && ok "a leftover line holding a key is not printed" || bad "leftover secret" "$o"
# Keys baked into committed build output are found, though build output isn't reviewed.
repo fa2; mkdir -p dist; echo "const k=\"$KEY\";" > dist/app.js; echo ok > a.js; o="$(bash "$C")"
has "$o" "dist/app.js:1 fp:[0-9a-f]{7}" && has "$o" "LEFT OUT: 1 changed file\(s\).*dist/app.js" && ok "secrets in committed dist/ are flagged, and left-out files are named" || bad "dist secret" "$o"
# An accepted secret stays accepted after its line moves; a new one in the same file is still flagged.
repo fa3; printf 'A=1\nSTRIPE_SECRET_KEY=%s\n' "$KEY" > .env; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"
FP="$(bash "$C" | sed -n 's/.*\.env:2 \(fp:[0-9a-f]*\).*/\1/p')"; bash "$K" NOTES "x" >/dev/null
printf 'BLOCKER|secret|.env:2|Possible secret (%s)\n' "$FP" | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null
bash "$FS" set accepted "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" -- "test key" >/dev/null
commit "env"; printf 'TOP=1\nA=1\nSTRIPE_SECRET_KEY=%s\n' "$KEY" > .env; o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 0" && has "$o" "accepted earlier \(not counted\): .env:3" && ok "an accepted secret isn't flagged again after its line moves" || bad "accepted secret moved" "$o"
printf 'BLOCKER|secret|.env:3|Possible secret (%s)\n' "$FP" | bash "$FS" add | grep -q "accepted earlier" && ok "findings.sh knows the moved secret was accepted" || bad "accepted secret add"
printf 'OTHER_SECRET_KEY=%s\n' "sk-proj-$(printf 'B%.0s' $(seq 1 30))" >> .env; o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 1" && has "$o" "\.env:4 fp:" && ok "a new secret in the same file is still flagged" || bad "new secret same file" "$o"
# A check that leaves a process running: it is stopped.
repo fa4; printf '{"name":"x","scripts":{"test":"sh -c \\"(sleep 7731 &) ; exit 0\\""}}\n' > package.json; echo a > a.js
o="$(bash "$C")"; sleep 1
has "$o" "test: PASS \(it left processes running; they were stopped\)" && ! pgrep -f "sleep 7731" >/dev/null && ok "processes a check leaves running are stopped" || { bad "leftover process" "$o"; pkill -9 -f "sleep 7731"; }
# Only the lockfile changed: free checks and the package check still run.
repo fa5; printf '{"name":"x","version":"1.0.0"}\n' > package.json; echo '{"lockfileVersion":3}' > package-lock.json; commit "pkg"; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
echo '{"lockfileVersion":3,"x":1}' > package-lock.json; o="$(bash "$C")"
has "$o" "STATUS: DEPS_ONLY" && has "$o" "SIZE: NO CODE" && has "$o" "dependencies: " && ok "a lockfile-only change runs the checks and the package check" || bad "lockfile only" "$o"
# A failed audit whose findings were all accepted can be rechecked; with nothing changed it can be logged.
repo fa6; echo a > a.js; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; printf 'FIX|x|a.js:1|meh\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL x >/dev/null
bash "$FS" set accepted "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" -- "fine" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: yes \(the last audit failed, but its findings were all accepted" && ok "a FAIL with every finding accepted offers a recheck" || bad "fail accepted ready" "$o"
o="$(bash "$C" --recheck)"; has "$o" "STATUS: NOTHING_CHANGED" && o2="$(bash "$K" NOTES "recheck: findings accepted")" && has "$o2" "Checkpoint moved" && ok "with nothing changed since, the recheck can be logged and moves the checkpoint" || bad "nothing changed" "$o$o2"
# An unfinished audit's record can't be logged by a later run that stopped early.
repo fa7; echo a > a.js; bash "$C" >/dev/null; o="$(AUDIT_BASE=nope bash "$C")"; o2="$(bash "$K" STOPPED x 2>&1)"
has "$o" "BAD_AUDIT_BASE" && has "$o2" "No audit in progress" && ok "a stale audit record isn't logged after a run that stopped early" || bad "stale pending" "$o2"
# A recheck run with AUDIT_BASE names that starting point.
repo fa8; echo a > a.js; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; printf 'FIX|x|a.js:1|meh\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL x >/dev/null
echo b > a.js; o="$(AUDIT_BASE=HEAD bash "$C" --recheck)"; has "$o" "BASE: [0-9a-f]+ \(from HEAD, as asked\)" && ok "a recheck with AUDIT_BASE says where it starts" || bad "recheck base note" "$o"
# A project's own .gitattributes gets the merge lines added.
repo fa9; mkdir -p .claude; echo "*.md text" > .claude/.gitattributes; echo a > a.js; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
grep -q '^\*\.md text' .claude/.gitattributes && grep -q '^audit-log.md merge=union' .claude/.gitattributes && grep -q '^audit-findings.md merge=union' .claude/.gitattributes && ok "an existing .gitattributes keeps its lines and gets the merge lines" || bad "gitattributes" "$(cat .claude/.gitattributes)"

# Recheck fixes.
# After a FAIL whose findings were accepted, a committed dist/ with a key is still scanned.
repo fb1; echo a > a.js; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; printf 'FIX|x|a.js:1|meh\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL x >/dev/null
bash "$FS" set accepted "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" -- "fine" >/dev/null
mkdir -p dist; echo "k=\"$KEY\"" > dist/app.js; o="$(bash "$C" --recheck)"
! has "$o" "NOTHING_CHANGED" && has "$o" "SECRETS_FLAGGED: 1" && has "$o" "STATUS: DEPS_ONLY" && ok "changes only in build output are still scanned, not called unchanged" || bad "nothing changed dist" "$o"
# An accepted secret's fingerprint is what counts: a different key on the same line is flagged.
repo fb2; printf 'const k = "%s";\n' "$KEY" > c.js; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; FP="$(bash "$C" | sed -n 's/.*c\.js:1 \(fp:[0-9a-f]*\).*/\1/p')"; bash "$K" NOTES x >/dev/null
printf 'BLOCKER|secret|c.js:1|Possible secret (%s)\n' "$FP" | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null
bash "$FS" set accepted "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" -- "test key" >/dev/null; commit "c"
printf 'const k = "%s";\n' "sk-proj-$(printf 'Z%.0s' $(seq 1 30))" > c.js; o="$(bash "$C")"
has "$o" "SECRETS_FLAGGED: 1" && ok "a different key on an accepted secret's line is flagged" || bad "fp same line" "$o"
# A step audit logged PARTIAL (files not reviewed) can't be rechecked: the step audit comes first.
repo fb3; echo a > a.js; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; printf 'BLOCKER|x|a.js:1|bad\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" PARTIAL "FAIL: x; not reviewed: b.js" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "RECHECK_READY: no \(the last audit didn't cover everything" && ok "after a PARTIAL step audit, a recheck isn't offered" || bad "partial step recheck" "$o"
# A .gitattributes without a final newline keeps its last rule.
repo fb4; mkdir -p .claude; printf '*.png binary' > .claude/.gitattributes; echo a > a.js; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
grep -qx '\*\.png binary' .claude/.gitattributes && ok "a .gitattributes without a final newline keeps its last line" || bad "gitattributes newline" "$(cat .claude/.gitattributes)"

# SAVE commits only the audit files, never other work.
repo fs1; echo a > a.js; commit "a"; echo b > a.js; echo new > n.js; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
printf 'NIT|x|a.js:1|y\n' | bash "$FS" add >/dev/null
o="$(bash "$K" SAVE)"; files="$(git show --name-only --format= HEAD | sort | tr '\n' ' ')"
has "$o" "Committed the audit files" && [ "$files" = ".claude/.gitattributes .claude/audit-findings.md .claude/audit-log.md " ] && [ "$(cat a.js)" = b ] && git status --porcelain | grep -q '^ M a.js' && git status --porcelain | grep -q '^?? n.js' \
  && ok "SAVE commits just the audit files and leaves other work uncommitted" || bad "save" "$o / $files / $(git status --porcelain)"
o="$(bash "$K" SAVE)"; has "$o" "already committed" && ok "SAVE twice makes no empty commit" || bad "save twice" "$o"
# Gitignored audit files aren't forced in; a cherry-pick in progress isn't touched; a failing hook commits nothing.
repo fs2; printf '.claude/\n' > .gitignore; commit "ign"; echo a > a.js; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
n0="$(git rev-list --count HEAD)"; o="$(bash "$K" SAVE)"
has "$o" "Not saved \(gitignored\)" && [ "$(git rev-list --count HEAD)" = "$n0" ] && ok "SAVE doesn't force gitignored audit files in" || bad "save ignored" "$o"
repo fs3; echo 1 > f.txt; commit "1"; git checkout -q -b side; echo 2 > f.txt; commit "2"; git checkout -q main; echo 3 > f.txt; commit "3"
git cherry-pick side >/dev/null 2>&1; echo 23 > f.txt; git add f.txt; bash "$C" >/dev/null; bash "$K" PASS x >/dev/null
o="$(bash "$K" SAVE)"; has "$o" "cherry-pick or revert is in progress" && [ -f "$(git rev-parse --git-path CHERRY_PICK_HEAD)" ] && ! git diff --cached --name-only | grep -q '^.claude/' \
  && ok "SAVE leaves a cherry-pick in progress alone" || bad "save cherry-pick" "$o"
git cherry-pick --abort >/dev/null 2>&1
repo fs4; echo a > a.js; commit "a"; printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit; echo b > a.js
bash "$C" >/dev/null; bash "$K" PASS x >/dev/null; n0="$(git rev-list --count HEAD)"; o="$(bash "$K" SAVE)"; rc=$?
[ $rc -ne 0 ] && has "$o" "Couldn't commit" && [ "$(git rev-list --count HEAD)" = "$n0" ] && [ "$(cat a.js)" = b ] && ok "a commit hook that refuses leaves everything as it was" || bad "save hook" "$o"

echo "full audit fixes (findings / rules)"
repo ff1; long="$(printf 'Страницата за плащане не проверява дали потребителят е влязъл %.0s' 1 2 3 4 5 6)"
printf 'FIX|x|src/а.js:1|%s\n' "$long" | bash "$FS" add >/dev/null
iconv -f UTF-8 -t UTF-8 .claude/audit-findings.md >/dev/null 2>&1 && [ "$(LC_ALL=C.UTF-8 bash "$FS" count open)" = 1 ] && LC_ALL=C.UTF-8 bash "$FS" list | grep -q 'а.js' \
  && ok "a long Cyrillic finding is cut without breaking the file" || bad "cyrillic cut" "$(LC_ALL=C.UTF-8 bash "$FS" list)"
printf 'FIX|x|a.js:1|leaks "sk-proj-AAAAAAAAAAAAAAAAAAAAAAAA" and /invite?token=abcdefghijklmnop\n' | bash "$FS" add >/dev/null
! grep -q 'AAAAAAAAAAAA\|abcdefghijklmnop' .claude/audit-findings.md && grep -q 'redacted' .claude/audit-findings.md && ok "a secret quoted in a finding is redacted" || bad "redact" "$(tail -1 .claude/audit-findings.md)"
o="$(AUDIT_SNAP='STATUS: SNAPSHOT_FAILED' bash "$FS" add <<< 'FIX|x|a.js:3|y' 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "must be the snapshot" && ! grep -q 'a.js:3' .claude/audit-findings.md && ok "a bad snapshot tag is refused" || bad "snap tag" "$o"
o="$(bash "$FS" set fixed 'a.*' 2>&1)"; rc=$?; [ $rc -ne 0 ] && has "$o" "Not a finding ID" && [ "$(bash "$FS" count fixed)" = 0 ] && ok "set refuses something that isn't an ID" || bad "id check" "$o"
# UI findings are the same place at any screen size.
printf 'NIT|error-handling|ui:/p (desktop + phone)|Console error: boom\n' | bash "$FS" add >/dev/null
bash "$FS" set accepted "$(bash "$FS" list | grep 'ui:/p' | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" -- ok >/dev/null
printf 'NIT|error-handling|ui:/p (phone)|Console error: boom\n' | bash "$FS" add | grep -q "accepted earlier" && ok "an accepted UI finding stays accepted at another screen size" || bad "ui accepted size"
printf 'NIT|error-handling|ui:/q (desktop + phone)|Console error: bang\n' | bash "$FS" add >/dev/null; echo /q > chk.txt
o="$(printf 'NIT|error-handling|ui:/q (phone)|Console error: bang\n' | bash "$FS" sync ui chk.txt)"
! has "$o" "FIXED" && [ "$(bash "$FS" list | grep -c 'ui:/q')" = 1 ] && ok "a UI problem seen at a different size isn't marked fixed and re-added" || bad "ui sync size" "$o"
# More than 60 to recheck: the rest are counted, not dropped.
repo ff2; SN="$(bash "$C" --snapshot)"; i=0; while [ $i -lt 65 ]; do echo "NIT|x|f$i.js:1|n$i"; i=$((i+1)); done | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null
has "$(bash "$FS" brief "$SN")" "\+5 more to recheck" && ok "a long recheck list says how many more there are" || bad "recheck overflow"
# Rules keep their severity, whatever the length or case.
repo fr1; o="$(bash "$RS" add "[auth-check] Every page checks the user. (blocker)")"; has "$o" "\(BLOCKER\)$" && ok "a lower-case (blocker) rule stays a BLOCKER" || bad "rule case" "$o"
o="$(bash "$RS" add "[x] $(printf 'word %.0s' $(seq 1 190)) (BLOCKER)")"; rc=$?; [ $rc -ne 0 ] && has "$o" "too long" && ok "an over-long rule is refused, not downgraded" || bad "rule long" "$o"
o="$(bash "$RS" add "[i18n] $(printf 'Всяка страница има български превод %.0s' 1 2 3 4 5) (BLOCKER)")"; has "$o" "^Added rule .*\(BLOCKER\)$" && ok "a 180-letter Cyrillic rule is accepted" || bad "rule cyrillic" "$o"

echo "guard.sh"

push() { git push -q origin "${1:-HEAD:main}" 2>&1 | grep -v 'acknowledgments\|push negotiation'; return "${PIPESTATUS[0]}"; }
audit() { bash "$C" >/dev/null; bash "$K" PASS "${1:-s}" >/dev/null; }
newremote() { rm -rf "$W/remote.git"; git init -q --bare "$W/remote.git"; git remote add origin "$W/remote.git"; }

repo grd; newremote
printf '#!/bin/sh\nhook=$(basename "$0")\necho "OLD HOOK ($hook): $(cat)"\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push
o="$(bash "$GS" on)"; has "$o" "Added the guard to the start of the existing pre-push hook" && has "$(bash "$GS" status)" "on \(warn\)" && ok "guard on keeps an existing hook in place" || bad "guard on" "$o"
o="$(push)"; rc=$?
[ $rc -eq 0 ] && has "$o" "main: no passed audit recorded yet" && has "$o" "OLD HOOK \(pre-push\): HEAD [0-9a-f]+ refs/heads/main" && ok "warns on an unaudited branch, still pushes; the old hook runs under its own name with git's input" || bad "guard warn" "$o"
echo a > a.js; audit; commit "a"; echo b > b.js; echo scratch > scratch.txt; audit s2; git add b.js; git commit -qm b
o="$(push)"; ! has "$o" "push guard" && ok "audited work pushes quietly, even with an uncommitted file in the snapshot" || bad "guard quiet" "$o"
bash "$GS" on --strict >/dev/null; [ "$(grep -c 'audit-guard (audit-for-claude-code)' .git/hooks/pre-push)" = 2 ] && ok "turning it on twice doesn't add the guard twice" || bad "guard twice" "$(cat .git/hooks/pre-push)"
echo c > c.js; commit "c"
o="$(push)"; rc=$?
[ $rc -ne 0 ] && has "$o" "main: 1 file\(s\) not audited yet \(c.js\)" && has "$o" "Push stopped \(strict mode\)" && ok "strict mode stops an unaudited push and names the file" || bad "guard strict" "$o"
git push -q --no-verify origin HEAD:main 2>/dev/null; audit s3
printf 'BLOCKER|x|c.js:1|bad\n' | bash "$FS" add >/dev/null
echo d > d.js; audit s4; commit "d"
o="$(push)"; rc=$?; [ $rc -ne 0 ] && has "$o" "1 open blocker" && ! has "$o" "not audited" && ok "strict mode stops a push while a blocker is open" || bad "guard blocker" "$o"
bash "$FS" set accepted "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" >/dev/null
grep -q "audit-log.md merge=union" .claude/.gitattributes && ok "the audit files merge without conflicts (.claude/.gitattributes)" || bad "gitattributes"
# Audited work on a new branch, merged back, and pushed from either: no warning.
git checkout -q -b feature; o="$(push feature:feature)"; ! has "$o" "push guard" && ok "a new branch with audited work pushes quietly" || bad "guard new branch" "$o"
echo f > f.js; audit s5; commit "f"; git checkout -q main; echo m > m.js; audit s6; commit "m"; git merge -q --no-edit feature
o="$(push)"; ! has "$o" "push guard" && ok "merging an audited branch pushes quietly" || bad "guard merge" "$o"
# Pushing another branch than the current one is checked too.
git checkout -q -b other; echo o > o.js; commit "o"; git checkout -q main
o="$(push other:other)"; rc=$?; [ $rc -ne 0 ] && has "$o" "other: 1 file\(s\) not audited yet \(o.js\)" && ok "pushing another branch checks that branch" || bad "guard other branch" "$o"
# A fresh clone: the commit that logged the last audit counts as audited.
git checkout -q main; git add -A .claude; git commit -qm "log" 2>/dev/null; git push -q --no-verify origin HEAD:main 2>/dev/null
git clone -q "$W/remote.git" "$W/grdc" 2>/dev/null; cd "$W/grdc"; bash "$GS" on --strict >/dev/null
o="$(push)"; ! has "$o" "push guard" && ok "a fresh clone of audited work pushes quietly" || bad "guard clone" "$o"
echo n > n.js; commit "n"; o="$(push)"; rc=$?; [ $rc -ne 0 ] && has "$o" "n.js" && ok "a fresh clone still catches new unaudited work" || bad "guard clone new" "$o"
# If the guard itself breaks, the push goes ahead.
cd "$W/grd"; sed -i.bak 's|bash "\(.*\)/guard.sh" check|bash "\1/missing.sh" check|' .git/hooks/pre-push; echo z > z.js; commit "z"
o="$(push)"; rc=$?; [ $rc -eq 0 ] && ok "a broken guard never stops a push" || bad "guard broken" "$o"
mv .git/hooks/pre-push.bak .git/hooks/pre-push
o="$(bash "$GS" off)"; has "$o" "Push guard off" && grep -q "OLD HOOK" .git/hooks/pre-push && ! grep -q "audit-guard" .git/hooks/pre-push && ! git config --get audit.guard >/dev/null && ok "guard off leaves the project's own hook as it was" || bad "guard off" "$o$(cat .git/hooks/pre-push)"
repo grdp; PG="$W/home3/.claude/plugins/cache/jordankraev/independent-audit/1.7/skills/audit/scripts"; mkdir -p "$PG"; cp "$GS" "$C" "$PG/"
o="$(bash "$PG/guard.sh" on)"; rm -rf "$W/home3"
[ -f .git/audit-guard/guard.sh ] && [ -f .git/audit-guard/collect.sh ] && grep -qF "$(pwd -P)/.git/audit-guard/guard.sh\" check" .git/hooks/pre-push && ! grep -q "plugins/cache" .git/hooks/pre-push \
  && has "$(bash .git/audit-guard/guard.sh status)" "on \(warn\)" && ok "from a plugin, the hook runs a copy that outlives plugin updates" || bad "guard plugin copy" "$o$(cat .git/hooks/pre-push)"
bash .git/audit-guard/guard.sh off >/dev/null; [ ! -e .git/audit-guard ] && [ ! -e .git/hooks/pre-push ] && ok "guard off removes the plugin copy too" || bad "guard off plugin copy"
repo grd3; bash "$GS" on >/dev/null; bash "$GS" off >/dev/null; [ ! -e .git/hooks/pre-push ] && ok "guard off removes a hook it created" || bad "guard off own" "$(cat .git/hooks/pre-push)"
printf '#!/usr/bin/env node\nconsole.log(1)\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push; o="$(bash "$GS" on 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "isn't a sh/bash script" && grep -q node .git/hooks/pre-push && ! grep -q audit-guard .git/hooks/pre-push && ok "a non-shell hook is left alone" || bad "guard node hook" "$o"
repo grd2; git config core.hooksPath .husky; o="$(bash "$GS" on 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "manages its git hooks itself" && has "$o" "guard.sh\" check" && [ ! -e .git/hooks/pre-push ] && ok "with core.hooksPath it explains instead of overwriting" || bad "guard hooksPath" "$o"

# Third guard audit: the cases it found.
gclone() { rm -rf "$W/$1"; git clone -q "$W/remote.git" "$W/$1" 2>/dev/null; cd "$W/$1"; bash "$GS" on --strict >/dev/null; }
repo gx; newremote; echo base2 > b0.js; audit g0; commit "g0"; git push -q --no-verify origin HEAD:main 2>/dev/null
# (b) two audited branches change the same file in different places, merged cleanly.
printf '1\n2\n3\n4\n5\n6\n7\n8\n' > shared.js; audit g1; commit "shared"; git push -q --no-verify origin HEAD:main 2>/dev/null
git checkout -q -b left; sed -i.bak 's/^1$/one/' shared.js; rm -f shared.js.bak; audit gl; commit "left"
git checkout -q main; git checkout -q -b right; sed -i.bak 's/^8$/eight/' shared.js; rm -f shared.js.bak; audit gr; commit "right"
git checkout -q main; git merge -q --no-edit left 2>/dev/null; git merge -q --no-edit right 2>/dev/null
bash "$GS" on --strict >/dev/null; o="$(push)"; rc=$?
[ $rc -eq 0 ] && ! has "$o" "shared.js" && ok "a clean merge of two audited branches pushes quietly" || bad "guard clean merge" "$o"
# A fresh clone pushing a branch audited on that branch, while main is checked out.
git checkout -q -b feat; echo ft > ft.js; audit gf; git add -A; git commit -qm "feat + log"; git push -q --no-verify origin feat:feat 2>/dev/null; git checkout -q main
gclone gxc; git checkout -q -b feat origin/feat 2>/dev/null; git checkout -q main
o="$(push feat:feat2)"; rc=$?; [ $rc -eq 0 ] && ! has "$o" "not audited" && ok "a fresh clone judges each pushed branch by its own log" || bad "guard other log" "$o"
# (a) audited elsewhere (another copy), pulled into a copy that has its own snapshots.
cd "$W/gx"; git checkout -q main; git push -q --no-verify origin HEAD:main 2>/dev/null
cd "$W/gxc"; git pull -q --no-rebase origin main 2>/dev/null; echo mine > mine.js; audit gm; git add -A; git commit -qm "mine"; git push -q --no-verify origin HEAD:main 2>/dev/null
cd "$W/gx"; echo far > far.js; audit gfar; git add -A; git commit -qm "far + log"; git push -q --no-verify origin HEAD:main 2>/dev/null
cd "$W/gxc"; git pull -q --no-rebase origin main 2>/dev/null; echo again > again.js; audit gag; git add -A; git commit -qm "again"
o="$(push)"; rc=$?; [ $rc -eq 0 ] && ! has "$o" "far.js" && ok "work audited in another copy and pulled in isn't flagged" || bad "guard pulled audit" "$o"
# After a merge a blocker fixed on one branch isn't counted as open.
repo gb; mkdir -p .claude; printf '%s\n' '- [x] 0843d | BLOCKER | x | a.js:1 | bad | found 2026-11-01 | fixed 2026-11-02' '- [ ] 0843d | BLOCKER | x | a.js:1 | bad | found 2026-11-01' > .claude/audit-findings.md
newremote; echo a > a.js; audit gbb; commit "a"; bash "$GS" on --strict >/dev/null
o="$(push)"; rc=$?; [ $rc -eq 0 ] && ! has "$o" "blocker" && ok "a blocker fixed on one branch isn't counted open after a merge" || bad "guard merged blocker" "$o"
o="$(bash "$FS" count blockers)"; [ "$o" = 0 ] && ok "findings counts fold merged duplicates too" || bad "findings fold read" "$o"
# Shared (symlinked) hooks and non-sh hooks are left alone.
repo gl2; mkdir -p scripts; printf '#!/bin/sh\necho shared\n' > scripts/pre-push; chmod +x scripts/pre-push; commit "hooks"
ln -s ../../scripts/pre-push .git/hooks/pre-push
o="$(bash "$GS" on 2>&1)"; rc=$?
[ $rc -ne 0 ] && has "$o" "link to a shared file" && [ -z "$(git status --porcelain)" ] && ok "a symlinked shared hook isn't changed" || bad "guard symlink" "$o"
repo gl3; printf '#!/usr/bin/env fish\necho hi\n' > .git/hooks/pre-push; o="$(bash "$GS" on 2>&1)"; rc=$?
[ $rc -ne 0 ] && ! grep -q audit-guard .git/hooks/pre-push && ok "a fish hook is left alone" || bad "guard fish" "$o"
printf '#!/usr/bin/env -S bash -e\necho hi\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push; o="$(bash "$GS" on 2>&1)"; grep -q audit-guard .git/hooks/pre-push && ok "an env bash hook gets the guard" || bad "guard env bash" "$o"
# Full-audit fixes.
# A hook that stops on any error (bash -e) still pushes when the guard itself breaks, in warn mode.
newremote; git push -q --no-verify origin HEAD:main 2>/dev/null; bash "$GS" on >/dev/null
sed -i.bak 's|bash "\(.*\)/guard.sh" check|bash "\1/missing.sh" check|' .git/hooks/pre-push; rm -f .git/hooks/pre-push.bak
echo e > e.js; commit "e"; o="$(push)"; rc=$?; [ $rc -eq 0 ] && ok "a broken guard doesn't stop a push in a bash -e hook" || bad "guard errexit" "$o"
# A push with nothing to send hands the project's own hook no input, as before.
repo gin; newremote; printf '#!/bin/sh\nwhile read -r l; do echo "GOT[$l]"; done\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push
echo a > a.js; commit "a"; git push -q --no-verify origin HEAD:main 2>/dev/null; bash "$GS" on >/dev/null
o="$(git push origin HEAD:main 2>&1)"; ! has "$o" "GOT\[" && ok "an up-to-date push gives the project's hook no input line" || bad "guard empty input" "$o"
# A hook the owner switched off stays off.
repo goff; printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-push; chmod -x .git/hooks/pre-push
o="$(bash "$GS" on 2>&1)"; rc=$?; [ $rc -ne 0 ] && has "$o" "switched off" && [ ! -x .git/hooks/pre-push ] && ! grep -q audit-guard .git/hooks/pre-push && ok "a switched-off hook isn't switched back on" || bad "guard disabled hook" "$o"
# A bug committed, failed by an audit, then fixed only in the working copy and passed
# on recheck: the buggy commit isn't counted as audited.
repo ghd; newremote; echo ok > base.js; audit h0; commit "base"; git push -q --no-verify origin HEAD:main 2>/dev/null; bash "$GS" on --strict >/dev/null
echo bug > f.js; commit "bug"; SN="$(bash "$C" | sed -n 's/^SNAPSHOT: //p')"; printf 'BLOCKER|x|f.js:1|bad\n' | AUDIT_SNAP="$SN" bash "$FS" add >/dev/null; bash "$K" FAIL "bug" >/dev/null
echo fixed > f.js; o="$(bash "$C" --recheck)"; has "$o" "MODE: recheck" || bad "guard head trust setup" "$o"
bash "$FS" set fixed "$(bash "$FS" list | sed -n 's/^- \[ \] \([0-9a-f]*\) .*/\1/p')" >/dev/null; bash "$K" PASS "recheck: fixed" >/dev/null
o="$(push)"; rc=$?; [ $rc -ne 0 ] && has "$o" "f.js" && ok "a commit whose files were changed before the audit isn't counted as audited" || bad "guard head trust" "$o"
git add f.js; git commit -qm "fix"; o="$(push)"; rc=$?; [ $rc -eq 0 ] && ok "once the audited version is committed it pushes" || bad "guard head trust 2" "$o"
# A big push stays quick.
repo gbig; newremote; echo s > s.js; audit gb0; commit "s"; i=0; while [ $i -lt 300 ]; do echo "$i" > "f$i.js"; i=$((i + 1)); done
k=0; while [ $k -lt 10 ]; do echo "$k" > "k.js"; audit "gbig$k"; k=$((k + 1)); done; commit "big"
bash "$GS" on >/dev/null; t0=$(date +%s); o="$(push)"; secs=$(( $(date +%s) - t0 ))
[ "$secs" -lt 8 ] && ! has "$o" "not audited" && ok "a 300-file push with 10 audits takes ${secs}s" || bad "guard speed ${secs}s" "$o"

# Fourth guard audit: merges must not hide new code.
repo gm; newremote; printf 'a\nb\nc\n' > m.js; audit gm0; commit "m"; git push -q --no-verify origin HEAD:main 2>/dev/null
git checkout -q -b left; printf 'LEFT\nb\nc\n' > m.js; audit gml; commit "l"
git checkout -q main; git checkout -q -b right; printf 'RIGHT\nb\nc\n' > m.js; audit gmr; commit "r"
git checkout -q main; git merge -q --no-edit left 2>/dev/null; git merge -q --no-edit right >/dev/null 2>&1
printf 'brand new code\nb\nc\n' > m.js; git add m.js; git commit -qm "resolve" 2>/dev/null
bash "$GS" on --strict >/dev/null; o="$(push)"; rc=$?
[ $rc -ne 0 ] && has "$o" "m.js" && ok "code written to resolve a merge conflict is flagged" || bad "guard conflict merge" "$o"
git push -q --no-verify origin HEAD:main 2>/dev/null; git push -q --no-verify origin left:left right:right 2>/dev/null
git checkout -q -b f2 left; printf 'x\n' > side.js; audit gms; commit "side"; git push -q --no-verify origin f2:f2 2>/dev/null; git checkout -q main
git merge -q --no-commit --no-ff f2 2>/dev/null; echo "sneaky" > extra.js; git add extra.js; git commit -qm "merge f2" 2>/dev/null
o="$(push)"; rc=$?; [ $rc -ne 0 ] && has "$o" "extra.js" && ok "a file edited during a merge of pushed branches is flagged" || bad "guard merge edit" "$o"
repo gsym; mkdir -p scripts; printf '#!/bin/sh\necho shared\n' > scripts/pre-push; chmod +x scripts/pre-push; ln -s ../../scripts/pre-push .git/hooks/pre-push
bash "$GS" on >/dev/null 2>&1; o="$(bash "$GS" status)"; has "$o" "line isn't in the shared hook yet" && ok "status explains a shared hook without the line" || bad "guard status symlink" "$o"
printf '#!/bin/sh\nAUDIT_GUARD_IN="$(cat)"; printf "%%s\\n" "$AUDIT_GUARD_IN" | bash "%s" check; [ $? -eq 3 ] && exit 1\n' "$GS" > scripts/pre-push
o="$(bash "$GS" status)"; has "$o" "on \(warn\), from the shared hook" && ok "status sees the guard in a shared hook" || bad "guard status shared" "$o"

# Fifth guard audit: renames in clean merges, speed with many merges, status after off.
repo grn; newremote; printf 'x\ny\nz\n' > old.js; echo k > keep.js; audit gr0; commit "o"; git push -q --no-verify origin HEAD:main 2>/dev/null
git checkout -q -b L; git mv old.js new.js; audit grl; commit "rename"
git checkout -q main; git checkout -q -b R; printf 'x\ny\nZED\n' > old.js; audit grr; commit "edit"
git checkout -q main; git merge -q --no-edit L 2>/dev/null; git merge -q --no-edit R 2>/dev/null
bash "$GS" on --strict >/dev/null; o="$(push)"; rc=$?
[ $rc -eq 0 ] && ! has "$o" "new.js" && ok "a clean merge with a rename on one side pushes quietly" || bad "guard rename merge" "$o"
repo gperf; newremote; echo s > s.js; audit gp0; commit "s"; git push -q --no-verify origin HEAD:main 2>/dev/null
i=0; while [ $i -lt 300 ]; do echo "$i" > "u$i.js"; i=$((i + 1)); done; commit "unaudited"
k=0; while [ $k -lt 20 ]; do git checkout -q -b "b$k" main~0 2>/dev/null; echo "$k" > "m$k.js"; commit "b$k"; git checkout -q main; git merge -q --no-ff --no-edit "b$k" 2>/dev/null; k=$((k + 1)); done
bash "$GS" on >/dev/null; t0=$(date +%s); o="$(push)"; secs=$(( $(date +%s) - t0 ))
[ "$secs" -lt 15 ] && has "$o" "not audited yet" && ok "320 unaudited files with 20 merges checked in ${secs}s" || bad "guard merge speed ${secs}s" "$o"
cd "$W/gsym"; bash "$GS" off >/dev/null; o="$(bash "$GS" status)"; has "$o" "on \(warn\), from the shared hook" && ok "status after off still sees the line in a shared hook" || bad "guard status after off" "$o"

# Sixth guard audit: many audited merges stay quick; excluded-only pushes are quiet.
repo gperf2; newremote; i=0; while [ $i -lt 1000 ]; do echo "$i" > "f$i.js"; i=$((i + 1)); done; audit gq0; commit "base"; git push -q --no-verify origin HEAD:main 2>/dev/null
k=0; while [ $k -lt 20 ]; do git checkout -q -b "c$k" main 2>/dev/null; echo "change $k" > "f$k.js"; audit "gq$k"; commit "c$k"; git checkout -q main; git merge -q --no-ff --no-edit "c$k" 2>/dev/null; k=$((k + 1)); done
nm="$(git rev-list --merges main --not --remotes | wc -l | tr -d ' ')"
bash "$GS" on --strict >/dev/null; t0=$(date +%s); o="$(push)"; rc=$?; secs=$(( $(date +%s) - t0 ))
[ "$nm" = 20 ] && [ $rc -eq 0 ] && [ "$secs" -lt 10 ] && ! has "$o" "not audited" && ok "1000 files with $nm audited merges pass in ${secs}s" || bad "guard audited merges speed ${secs}s rc=$rc merges=$nm" "$o"
repo gex; newremote; git push -q --no-verify origin HEAD:main 2>/dev/null; bash "$GS" on --strict >/dev/null; mkdir -p .claude; echo "- note" >> .claude/audit-log.md; commit "log only"
o="$(push)"; rc=$?; [ $rc -eq 0 ] && ! has "$o" "push guard" && ok "a push that only changes audit files is quiet" || bad "guard excluded only" "$o"

echo "ui.mjs"

if [ -z "$(AUDIT_BROWSER= node "$UI" --which 2>/dev/null)" ]; then
  echo "  SKIPPED: no Chrome, Edge, Brave or Chromium found - the UI check's tests did not run"; SKIPS=$((SKIPS + 1))
else
# A static site with every kind of problem.
repo uis; mkdir -p site
cat > site/index.html <<'EOF'
<!doctype html><html><head><title>Home</title><meta name="viewport" content="width=device-width,initial-scale=1"></head><body>
<h1>Home</h1><a href="/about.html">About</a> <a href="/missing.html">Broken</a> <a href="/logout">Log out</a>
<div class="hero" style="width:900px">wide</div><img src="/nope.png">
<script>console.error("boom"); fetch("/api/x"); undefinedFn();</script></body></html>
EOF
printf '<!doctype html><html><head><title>About</title><meta name="viewport" content="width=device-width,initial-scale=1"></head><body><p>About</p><script>alert("hi")</script></body></html>\n' > site/about.html
o="$(node "$UI")"; U="$(git rev-parse --git-path audit-ui)"
has "$o" "served the files in site/" && has "$o" "CHECKED: 2 page" && has "$o" "STATUS: UI_PROBLEMS 6" && ok "static site served and checked; an alert() doesn't stop it" || bad "ui static" "$o"
for want in 'FIX\|broken-flow\|ui:/\|Link to /missing.html is broken \(404\)' 'FIX\|layout\|ui:/ \(phone\)\|Page scrolls sideways on a phone \(widest: div.hero\)' \
  'FIX\|broken-flow\|ui:/ \(desktop \+ phone\)\|Request failed: 404 /api/x' 'FIX\|broken-flow\|ui:/ \(desktop \+ phone\)\|Request failed: 404 /nope.png' \
  'FIX\|error-handling\|ui:/ \(desktop \+ phone\)\|Script error: ReferenceError: undefinedFn is not defined' 'NIT\|error-handling\|ui:/ \(desktop \+ phone\)\|Console error: boom'; do
  grep -qE "^$want$" "$U/problems.txt" || bad "ui problem missing: $want" "$(cat "$U/problems.txt")"
done; ok "ui finds script and console errors, failed requests, broken links and sideways scrolling"
[ "$(cat "$U/checked.txt")" = "$(printf '/\n/about.html')" ] && [ -s "$U/phone-home.jpg" ] && [ -s "$U/desktop-about-html.jpg" ] && ok "ui writes the checked pages and screenshots" || bad "ui files" "$(ls "$U")"
! has "$o" "CHECKED:.*logout" && has "$o" "NOT FOLLOWED.*/logout" && ok "ui doesn't follow a log-out link" || bad "ui logout" "$o"
# Findings: sync adds them, and a re-run after a fix closes only what's fixed.
SN="$(bash "$C" --snapshot)"; AUDIT_SNAP="$SN" bash "$FS" sync ui "$U/checked.txt" < "$U/problems.txt" >/dev/null
[ "$(bash "$FS" count open)" = 6 ] && ok "ui problems recorded as findings" || bad "ui sync add" "$(bash "$FS" list)"
EID="$(bash "$FS" list | grep 'undefinedFn' | sed 's/^- \[ \] \([0-9a-f]*\) .*/\1/')"; KID="$(bash "$FS" list | grep 'api/x' | sed 's/^- \[ \] \([0-9a-f]*\) .*/\1/')"
sed -i.bak 's/ undefinedFn();//' site/index.html; rm -f site/index.html.bak; node "$UI" >/dev/null
o="$(bash "$FS" sync ui "$U/checked.txt" < "$U/problems.txt")"
has "$o" "FIXED \(no longer found\): $EID" && [ "$(bash "$FS" count open)" = 5 ] && bash "$FS" list | grep -q "^- \[ \] $KID " && ok "a re-run closes the fixed problem and keeps the others' IDs" || bad "ui sync fix" "$o"
o="$(bash "$K" UI "NOTES: 5 problems")"; has "$o" "Logged UI check. Checkpoint not moved" && grep -q ' · UI · .*NOTES: 5 problems' .claude/audit-log.md && ok "a UI check is logged without moving the checkpoint" || bad "ui checkpoint" "$o"

# An app with a dev script: started, sign-in pages skipped, file links checked, stopped after.
repo uid; mkdir -p node_modules
cat > server.js <<'EOF'
const http = require('http'), fs = require('fs'), port = Number(process.env.PORT);
http.createServer((q, r) => {
  if (q.url === '/') { r.writeHead(200, {'content-type': 'text/html'}); return r.end('<!doctype html><meta name="viewport" content="width=device-width"><h1>App</h1><a href="/account">Account</a> <a href="/files/report.pdf">Report</a> <a href="/sign-out">Out</a>'); }
  if (q.url === '/account') { r.writeHead(302, {location: '/login'}); return r.end(); }
  if (q.url === '/login') { r.writeHead(200, {'content-type': 'text/html'}); return r.end('<h1>Log in</h1>'); }
  if (q.url === '/sign-out') { fs.writeFileSync('SIGNED_OUT', '1'); }
  r.writeHead(404, {'content-type': 'text/html'}); r.end('<h1>404</h1>');
}).listen(port, () => console.log(`  ➜  Local:   http://localhost:${port}/`));
EOF
printf '{"name":"x","scripts":{"dev":"node server.js"}}\n' > package.json
o="$(node "$UI")"; port="$(printf '%s\n' "$o" | sed -n 's|^APP: http://localhost:\([0-9]*\)/.*|\1|p')"
has "$o" "started with: npm run dev" && has "$o" "SKIPPED: /account \(redirected to sign-in\)" && has "$o" "Link to /files/report.pdf is broken \(404\)" && [ ! -f SIGNED_OUT ] \
  && ok "dev server started; sign-in page skipped; file link checked; sign-out never visited" || bad "ui dev" "$o"
sleep 1; ! node -e "require('net').connect($port,'127.0.0.1').on('connect',()=>process.exit(0)).on('error',()=>process.exit(1))" && ok "the dev server is stopped afterwards" || bad "ui dev stopped (port $port)"
printf '{"name":"x","scripts":{"dev":"node -e \\"console.error(%s); process.exit(1)\\""}}\n' "'Error: DATABASE_URL is missing'" > package.json
o="$(node "$UI")"; has "$o" "UI_SKIPPED \(the app stopped before it was ready \(npm run dev\): Error: DATABASE_URL is missing\)" && ok "an app that crashes on start is explained" || bad "ui crash" "$o"
rm -rf node_modules; printf '{"dependencies":{"vite":"5"},"scripts":{"dev":"x"}}\n' > package.json; o="$(node "$UI")"; has "$o" "packages aren't installed" && ok "missing packages are explained" || bad "ui no modules" "$o"
o="$(node "$UI" --url http://127.0.0.1:9)"; has "$o" "UI_SKIPPED \(nothing answers at" && ok "--url with nothing running is explained" || bad "ui url" "$o"
o="$(AUDIT_BROWSER=/nope node "$UI")"; has "$o" "AUDIT_BROWSER is set to /nope" && ok "a wrong AUDIT_BROWSER is explained" || bad "ui browser" "$o"
# A single-page app that crashes renders nothing.
repo uib; printf '<!doctype html><body><div id="root"></div><script>document.getElementById("root").innerHTML = render();</script></body>\n' > index.html
o="$(node "$UI")"; has "$o" "Page is blank \(nothing shown\)" && has "$o" "render is not defined" && ok "a blank page from a crashed app is reported" || bad "ui blank" "$o"
# Audit fixes: a bare % in a link, folder pages, underscore sign-out, zero-dependency apps, partial pages.
repo uix; mkdir -p site/blog
printf '<!doctype html><meta name="viewport" content="width=device-width"><h1>Home</h1><a href="/deals/50%%-off">Deal</a> <a href="/blog">Blog</a> <a href="/users/sign_out">Out</a>\n' > site/index.html
printf '<!doctype html><meta name="viewport" content="width=device-width"><h1>Blog</h1><img src="hero.png" alt="">\n' > site/blog/index.html
printf 'GIF89a\001\000\001\000\200\000\000\000\000\000\377\377\377!\371\004\001\000\000\000\000,\000\000\000\000\001\000\001\000\000\002\002D\001\000;' > site/blog/hero.png
mkdir -p "site/блог"; cp site/blog/index.html site/blog/hero.png "site/блог/"; printf '<a href="/блог">Блог</a>\n' >> site/index.html
o="$(node "$UI")"
has "$o" "CHECKED: 3 page" && ! has "$o" "hero.png" && ! has "$o" "CHECKED:.*sign_out" && has "$o" "Link to /deals/50%-off is broken \(404\)" \
  && ok "a % in a link, a folder page with relative images and a sign_out link are all handled" || bad "ui audit fixes" "$o"
links=""; i=0; while [ $i -lt 45 ]; do links="$links<a href=\"/f/$i.pdf\">f$i</a> "; i=$((i+1)); done
printf '<!doctype html><meta name="viewport" content="width=device-width"><h1>Files</h1>%s\n' "$links" > site/index.html
o="$(node "$UI")"; U="$(git rev-parse --git-path audit-ui)"
has "$o" "PARTLY CHECKED.*: /" && ! grep -qx / "$U/checked.txt" && ok "a page whose links weren't all checked stays open for sync" || bad "ui partial" "$o"
repo uiz; printf 'require("http").createServer((q,r)=>{r.writeHead(200,{"content-type":"text/html"});r.end("<h1>Zero deps</h1>")}).listen(process.env.PORT)\n' > server.js
printf '{"name":"z","scripts":{"start":"node server.js"}}\n' > package.json
o="$(node "$UI")"; has "$o" "STATUS: UI_CLEAN" && ok "an app with no dependencies starts without npm install" || bad "ui zero deps" "$o"

# Full-audit fixes: one app with each case.
repo uif; mkdir -p node_modules
cat > server.js <<'EOF'
const http = require('http'), fs = require('fs'), { spawn } = require('child_process'), port = Number(process.env.PORT);
spawn('sh', ['-c', 'trap "" TERM; sleep 4321'], { stdio: 'ignore' });    // a helper that ignores SIGTERM
const html = b => '<!doctype html><meta name="viewport" content="width=device-width"><body>' + b + '</body>';
http.createServer((q, r) => {
  const send = (st, b, h) => { r.writeHead(st, Object.assign({ 'content-type': 'text/html' }, h || {})); r.end(b); };
  if (q.url === '/') return send(200, html('<h1>App</h1><a href="/dash">Dash</a> <a href="/export">Export</a> <a href="/s?q=a|b">Search</a> <a href="/slow">Slow</a> <a href="/invites/1/accept">Accept</a> <a href="/gone">Gone</a> <a href="/deletepost.php?id=5">Del</a> <a href="/resetpassword">Reset</a> <a href="/slowfetch">SF</a> <a href="/share?key=abcdefghijkl&state=mnopqrstuvwx">Share</a>'
    + '<script>fetch("/api/me"); console.error("auth failed for token=sk_live_ABCDEFGHIJKLMNOPQRST")</script>'));
  if (q.url === '/api/me') return send(401, '{}', { 'content-type': 'application/json' });
  if (q.url === '/dash') return send(302, '', { location: 'http://127.0.0.1:' + port + '/login' });
  if (q.url === '/export') { r.writeHead(200, { 'content-type': 'text/csv', 'content-disposition': 'attachment; filename="x.csv"' }); return r.end('a,b\n'); }
  if (q.url.startsWith('/s?')) return send(200, html('<h1>Search</h1><script>console.error("search broke")</script>'));
  if (q.url === '/slow') return send(200, html('<h1>Slow</h1><img src="/never.png">'));
  if (q.url === '/never.png') return;                         // never answers
  if (q.url.includes('accept') || q.url.includes('delete') || q.url.includes('reset')) { fs.writeFileSync('ACCEPTED', '1'); return send(200, html('ok')); }
  if (q.url === '/slowfetch') return send(200, html('<h1>SF</h1><script>fetch("/api/slow")</script>'));
  if (q.url === '/api/slow') return setTimeout(() => send(500, '{}', { 'content-type': 'application/json' }), 1500);
  if (q.url.startsWith('/share')) return send(200, html('<h1>Share</h1><script>console.error("share broke")</script>'));
  send(404, html('<h1>404</h1>'));
}).listen(port, () => console.log(`Local: http://localhost:${port}/`));
EOF
printf '{"name":"x","scripts":{"dev":"node server.js"}}\n' > package.json
o="$(AUDIT_UI_TIMEOUT=240 node "$UI")"; U="$(git rev-parse --git-path audit-ui)"; sleep 1
! pgrep -f "sleep 4321" >/dev/null && ok "helpers the app started are stopped, even ones that ignore SIGTERM" || { bad "ui leftover helper" "$(pgrep -af 'sleep 4321')"; pkill -9 -f "sleep 4321"; }
has "$o" "/dash \(goes to another site, 127.0.0.1" && ! grep -q 'ui:/dash' "$U/problems.txt" && ok "a page that goes to another site is skipped, not judged" || bad "ui other site" "$o"
! grep -q 'export' "$U/problems.txt" && ok "a link that downloads a file isn't reported broken" || bad "ui download" "$(cat "$U/problems.txt")"
! grep -q 'api/me' "$U/problems.txt" && ok "a 401 from a background request isn't reported" || bad "ui 401" "$(cat "$U/problems.txt")"
grep -q '^NIT|error-handling|ui:/s?q=a%7Cb (desktop + phone)|Console error: search broke$' "$U/problems.txt" && ok "a | in a page address doesn't break the finding" || bad "ui pipe" "$(cat "$U/problems.txt")"
! grep -qx '/slow' "$U/checked.txt" && has "$o" "PARTLY CHECKED.*/slow" && ok "a page that didn't finish loading isn't listed as checked" || bad "ui slow" "$o"
[ ! -f ACCEPTED ] && ok "accept, deletepost.php and resetpassword links aren't followed" || bad "ui accept link"
grep -q '^FIX|broken-flow|ui:/slowfetch (desktop + phone)|Request failed: 500 /api/slow$' "$U/problems.txt" && ok "an API call that fails after a second and a half is still caught" || bad "ui slow fetch" "$(cat "$U/problems.txt")"
! grep -q 'abcdefghijkl\|mnopqrstuvwx' "$U/problems.txt" "$U/checked.txt" && ! has "$o" "abcdefghijkl|mnopqrstuvwx" && grep -q 'ui:/share?key=\[redacted\]&state=\[redacted\]' "$U/problems.txt" \
  && grep -qx '/share?key=\[redacted\]&state=\[redacted\]' "$U/checked.txt" && ok "key= and state= values are redacted the same way in every file" || bad "ui param redact" "$(cat "$U/problems.txt" "$U/checked.txt")"
SN="$(bash "$C" --snapshot)"; AUDIT_SNAP="$SN" bash "$FS" sync ui "$U/checked.txt" < "$U/problems.txt" >/dev/null
bash "$FS" list | grep -q 'ui:/share?key=\[redacted\]&state=\[redacted\] (desktop + phone) | Console error: share broke' && ok "findings.sh stores the same redacted address" || bad "ui param redact findings" "$(bash "$FS" list)"
! grep -q 'ABCDEFGHIJKLMNOP' "$U/problems.txt" && ! has "$o" "ABCDEFGHIJKLMNOP" && grep -q 'token=\[redacted\]' "$U/problems.txt" && ok "a token in a console message is redacted" || bad "ui redact" "$(cat "$U/problems.txt")"
grep -q '^FIX|broken-flow|ui:/|Link to /gone is broken (404)$' "$U/problems.txt" && ok "a broken link is reported once, at the page linking to it" || bad "ui broken link" "$(cat "$U/problems.txt")"

# Recheck fixes: script redirects, live connections, addresses with codes, whole-word risky links.
repo uig; mkdir -p site
printf '<!doctype html><body><h1>Home</h1><a href="/cr.html">CR</a> <a href="/sse.html">SSE</a> <a href="/banner.html">Banner</a> <a href="/cb.html?code=abcdefghij12">CB</a> <a href="/users/deleteAccount">Del</a></body>\n' > site/index.html
printf '<!doctype html><body><script>location.replace("http://localhost:" + location.port + "/banner.html")</script></body>\n' > site/cr.html
printf '<!doctype html><body><h1>Live</h1><script>new EventSource("/stream")</script></body>\n' > site/sse.html
printf '<!doctype html><body><h1>Banner</h1></body>\n' > site/banner.html
printf '<!doctype html><body><h1>CB</h1><img src="/nope.png"></body>\n' > site/cb.html
o="$(AUDIT_UI_TIMEOUT=120 node "$UI")"; U="$(git rev-parse --git-path audit-ui)"
has "$o" "/cr.html \(goes to another site" && ok "a page that a script sends to another site is skipped" || bad "ui script redirect" "$o"
grep -qx '/banner.html' "$U/checked.txt" && has "$o" "NOT FOLLOWED.*deleteAccount" && ok "risky words match whole words only, and skipped links are named" || bad "ui risky words" "$o"
! grep -q 'abcdefghij12' "$U/problems.txt" "$U/checked.txt" && ! has "$o" "abcdefghij12" && ok "a code in a page address is redacted everywhere" || bad "ui key redact" "$o"
! has "$o" "PARTLY CHECKED.*sse" && ok "a page with a live connection isn't stuck as partly checked" || bad "ui sse" "$o"
# The risky-link rule: action words joined to more letters are skipped, nouns are visited.
o="$(node --input-type=module -e "
$(sed -n '/^const STRONG = /,/^const risky = /p' "$UI")
const skip = ['/deletepost.php?id=5','/resetpassword','/clearcart','/logoutall','/users/5/unblock','/accounts/9/reactivate','/users/deleteAccount','/blockuser.php?id=1','/payinvoice?id=2','/buynow','/orders/5/pay','/mark-all-as-read','/unsubscribe','/upvote','/bulkdelete','/admin/userdelete.php','/?add-to-cart=123','/cart/add/5','/trash/restore','/resend-verification','/favorite/5','/unfollow/3','/follow/5','/post/5/trash','/groups/5/join','/notifications/read-all','/poll_vote.php?id=2','/postLike?id=5','/cart_add.php?id=5','/vote-up/5'];
const visit = ['/banner','/bank','/blog','/archives','/clearance','/confirmation','/acceptable-use','/approved-suppliers','/payments/history','/paypal-info','/publishers','/buyers','/kanban','/cancelled','/order-cancelled','/follow-us','/favorites','/add-ons','/presets','/dropdown-demo','/restaurants','/removals','/deleted-items','/cart','/wishlist','/services/blog-outreach','/catalog-outlet','/blog/my-favorite-tools','/collections/customer-favorite','/help/add-a-team-member','/join-our-team','/blog/bread-allergy','/my-post-likes'];
const wrong = [...skip.filter(k => !risky(k)), ...visit.filter(k => risky(k))];
console.log(wrong.length ? 'WRONG ' + wrong.join(' ') : 'RIGHT');
" 2>&1)"; [ "$o" = RIGHT ] && ok "risky links are skipped and ordinary pages like /archives and /bank are visited" || bad "ui risky rule" "$o"

# A page whose phone check is cut off by the time limit is named as partly checked, not dropped.
repo uit; mkdir -p node_modules
printf '%s\n' 'let n = 0; require("http").createServer((q, r) => { const d = q.url === "/" && n++ > 0 ? 21000 : 0; setTimeout(() => { r.writeHead(200, {"content-type": "text/html"}); r.end("<h1>Hi</h1>"); }, d); }).listen(process.env.PORT, () => console.log("http://localhost:" + process.env.PORT + "/"))' > server.js
printf '{"name":"x","scripts":{"dev":"node server.js"}}\n' > package.json
o="$(AUDIT_UI_TIMEOUT=66 node "$UI")"; U="$(git rev-parse --git-path audit-ui)"
has "$o" "CHECKED: 1 page" && has "$o" "PARTLY CHECKED.*: /" && ! grep -qx / "$U/checked.txt" && ! has "$o" "finish loading" && ok "a page cut off by the time limit before its phone check is named as partly checked" || bad "ui time cut" "$o"

mkdir -p .claude; printf '{"start":' > .claude/audit-ui.json; o="$(node "$UI")"; has "$o" "audit-ui.json isn't valid JSON" && ok "a broken settings file is explained" || bad "ui bad json" "$o"
fi

echo "installers"
cd "$HERE"; python3 build.py --check >/dev/null || { bad "dist/ out of date (run python3 build.py)"; }
SH="$HERE/dist/audit-for-claude-code.sh"

# Finding: a friend's own auditor agent was overwritten without a backup.
H="$W/home"; rm -rf "$H"; mkdir -p "$H/.claude/agents"; echo "my own agent" > "$H/.claude/agents/auditor.md"
HOME="$H" bash "$SH" >/dev/null
[ "$(cat "$H/.claude/agents/auditor.md.bak")" = "my own agent" ] && cmp -s "$H/.claude/agents/auditor.md" "$HERE/src/auditor.md" \
  && ok "existing foreign file kept as .bak" || bad "backup"
rm "$H/.claude/agents/auditor.md.bak"; HOME="$H" bash "$SH" >/dev/null
H3="$W/home3"; mkdir -p "$H3/.claude/skills/audit"; printf '# Audit\nmy own skill\n' > "$H3/.claude/skills/audit/SKILL.md"
HOME="$H3" bash "$SH" >/dev/null
grep -q "my own skill" "$H3/.claude/skills/audit/SKILL.md.bak" 2>/dev/null && ok "someone else's audit skill is backed up too" || bad "foreign skill backup"
[ ! -f "$H/.claude/agents/auditor.md.bak" ] && ok "re-installing over our own files makes no .bak" || bad "needless .bak"

# Finding: --project from a subfolder, or with .claude gitignored, left nothing committed.
repo proj; echo ".claude/" > .gitignore; commit; mkdir -p sub/deep; cd sub/deep
o="$(bash "$SH" --project 2>&1)"
cd "$W/proj"
[ "$(git ls-files .claude | wc -l | tr -d ' ')" = 17 ] && [ -z "$(git status --porcelain -- .claude)" ] \
  && ok "--project from a subfolder with .claude ignored commits the 17 files" || bad "--project commit" "$o"
has "$o" "audit-log.md and audit-findings.md would be gitignored" && ok "warns that the log would be ignored" || bad "ignore warning" "$o"
[ "$(git log --oneline | wc -l | tr -d ' ')" = 3 ] && [ "$(git show --stat --format= HEAD | grep -c '|')" = 17 ] \
  && ok "the commit contains only the /audit files" || bad "commit contents" "$(git show --stat HEAD)"
o="$(bash "$SH" --project 2>&1)"; has "$o" "Already committed" && ok "re-running --project is a no-op" || bad "rerun" "$o"
# The installed project copy finds its own helpers.
printf 'x\n' > a.js
o="$(bash .claude/skills/audit/scripts/collect.sh)"; has "$o" "A	a.js" && ! has "$o" "\.claude/" && ok "project install runs and doesn't audit itself" || bad "project helpers" "$o"

# Personal installer.
if [ -f "$HERE/dist/install-audit.sh" ]; then
  H2="$W/home2"; mkdir -p "$H2"; HOME="$H2" bash "$HERE/dist/install-audit.sh" >/dev/null
  [ -x "$H2/.claude/audit/collect.sh" ] && [ -x "$H2/.claude/audit/findings.sh" ] && [ -f "$H2/.claude/audit/ui.mjs" ] && [ -f "$H2/.claude/agents/auditor.md" ] && ok "personal installer writes helpers + agent" || bad "personal installer"
fi
# The plugin carries the same skill, helpers and auditor as the installer.
PL="$HERE/plugins/independent-audit"
cmp -s "$HERE/dist/SKILL.md" "$PL/skills/audit/SKILL.md" && cmp -s "$HERE/src/auditor.md" "$PL/agents/auditor.md" && cmp -s "$HERE/src/auditor.md" "$PL/skills/audit/auditor.md" \
  && [ -x "$PL/skills/audit/scripts/collect.sh" ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['name']=='independent-audit'" "$PL/.claude-plugin/plugin.json" \
  && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['plugins'][0]['source']=='./plugins/independent-audit'" "$HERE/.claude-plugin/marketplace.json" \
  && ok "the plugin carries the built skill, helpers and auditor" || bad "plugin contents"
N1="$(python3 -c "import sys; sys.path.insert(0, '$HERE'); import build; print(build.SCRIPTS[-1])")"
# Run the plugin's own lookup line from its SKILL.md, with the skill folder Claude Code would fill in.
LK="$(grep -m1 '^for d in "\${CLAUDE_SKILL_DIR}/scripts"' "$PL/skills/audit/SKILL.md")"
d="$(cd "$W" && HOME="$W/nohome" CLAUDE_SKILL_DIR="$PL/skills/audit" bash -c "$LK")"
[ -n "$LK" ] && has "$LK" "/$N1\"" || d="lookup line not found"
[ "$d" = "$PL/skills/audit/scripts" ] && ok "the skill's helper lookup finds the plugin's own scripts" || bad "plugin helper lookup" "$d"

# Installers: every file lands where the skill looks for it, upgrades are clean,
# foreign files are kept, and nothing outside .claude is touched.
H3="$W/home3"; mkdir -p "$H3"; printf 'mine\n' > "$H3/keep.txt"
HOME="$H3" bash "$HERE/dist/audit-for-claude-code.sh" >/dev/null 2>&1
for f in collect.sh checkpoint.sh findings.sh rules.sh guard.sh ui.mjs undo.sh ci-mode.md setup-mode.md; do cmp -s "$HERE/src/$f" "$H3/.claude/skills/audit/scripts/$f" || bad "global install: $f differs or missing"; done
cmp -s "$HERE/src/auditor.md" "$H3/.claude/agents/auditor.md" && cmp -s "$HERE/dist/SKILL.md" "$H3/.claude/skills/audit/SKILL.md" && ok "the global installer installs every file as built" || bad "global install files"
NEWEST="$(python3 -c "import sys; sys.path.insert(0, '$HERE'); import build; print(build.SCRIPTS[-1])" 2>/dev/null || echo ui.mjs)"
d="$(cd "$W" && for d in .claude/skills/audit/scripts "$H3/.claude/skills/audit/scripts" "$H3/.claude/audit"; do [ -f "$d/$NEWEST" ] && echo "$d" && break; done)"
[ "$d" = "$H3/.claude/skills/audit/scripts" ] && ok "the skill's helper lookup finds the global install" || bad "helper lookup" "$d"
[ "$(cd "$H3" && find . -type f ! -path './.claude/*' | sort | tr '\n' ' ')" = "./keep.txt " ] && ok "the installer touches nothing outside ~/.claude" || bad "outside .claude" "$(cd "$H3" && find . -type f ! -path './.claude/*')"
H4="$W/home4"; mkdir -p "$H4/.claude/skills/audit/scripts" "$H4/.claude/agents"; echo "my own helper" > "$H4/.claude/skills/audit/scripts/ui.mjs"; echo "my agent" > "$H4/.claude/agents/auditor.md"
HOME="$H4" bash "$HERE/dist/audit-for-claude-code.sh" >/dev/null 2>&1
grep -q "my own helper" "$H4/.claude/skills/audit/scripts/ui.mjs.bak" && grep -q "my agent" "$H4/.claude/agents/auditor.md.bak" && cmp -s "$HERE/src/ui.mjs" "$H4/.claude/skills/audit/scripts/ui.mjs" && ok "someone else's files are kept as .bak" || bad "foreign .bak"
HOME="$H4" bash "$HERE/dist/audit-for-claude-code.sh" >/dev/null 2>&1; [ "$(find "$H4" -name '*.bak' | wc -l | tr -d ' ')" = 2 ] && ok "re-running the installer upgrades in place without new backups" || bad "reinstall bak"
if git -C "$HERE" cat-file -e 218b90e 2>/dev/null; then
  H5="$W/home5"; mkdir -p "$H5"; git -C "$HERE" show 218b90e:dist/audit-for-claude-code.sh > "$W/old.sh" 2>/dev/null && HOME="$H5" bash "$W/old.sh" >/dev/null 2>&1
  HOME="$H5" bash "$HERE/dist/audit-for-claude-code.sh" >/dev/null 2>&1
  [ -z "$(find "$H5" -name '*.bak')" ] && cmp -s "$HERE/src/ui.mjs" "$H5/.claude/skills/audit/scripts/ui.mjs" && ok "upgrading from v1.1 replaces the old files cleanly" || bad "upgrade v1.1" "$(find "$H5" -name '*.bak')"
else
  echo "  SKIPPED: the v1.1 upgrade test needs the project's full git history"; SKIPS=$((SKIPS + 1))
fi
repo pm; git checkout -q -b side; echo s > s.txt; commit "s"; git checkout -q main; echo m > s.txt; commit "m"; git merge -q side >/dev/null 2>&1
o="$(bash "$HERE/dist/audit-for-claude-code.sh" --project 2>&1)"; has "$o" "merge or rebase is in progress" && ok "a project install during a merge says to finish the merge first" || bad "install during merge" "$o"

echo "staged fixes, undo, report"
U="$HERE/src/undo.sh"

# A stage's recheck judges only that stage's findings; the rest of the audit's wait apart.
repo stg; echo one > a.js; o="$(bash "$C")"; S1="$(printf '%s\n' "$o" | sed -n 's/^SNAPSHOT: //p')"
printf 'NIT|other|a.js:1|Older one\n' | AUDIT_SNAP=1111111 bash "$FS" add >/dev/null
o="$(printf 'BLOCKER|auth-check|a.js:1|Stage one item\nFIX|other|a.js:2|Stage two item\n' | AUDIT_SNAP="$S1" bash "$FS" add)"
I1="$(printf '%s\n' "$o" | sed -n '1s/ .*//p')"; I2="$(printf '%s\n' "$o" | sed -n '2s/ .*//p')"
o="$(bash "$FS" brief "$S1" "$I1")"
tr="$(printf '%s\n' "$o" | sed -n '/^TO RECHECK/,/^LATER STAGES/p')"; ls_="$(printf '%s\n' "$o" | sed -n '/^LATER STAGES/,/^OTHER OPEN/p')"; ot="$(printf '%s\n' "$o" | sed -n '/^OTHER OPEN/,/^ACCEPTED/p')"
has "$tr" "Stage one item" && ! has "$tr" "Stage two item" && has "$ls_" "Stage two item" && has "$ot" "Older one" && ! has "$ot" "Stage" \
  && ok "a stage's recheck lists only that stage's findings to verify" || bad "stage brief" "$o"
o="$(bash "$FS" brief "$S1")"; has "$(printf '%s\n' "$o" | sed -n '/^TO RECHECK/,/^OTHER OPEN/p')" "Stage two item" && ! has "$o" "LATER STAGES" && ok "without IDs, the recheck brief is as before" || bad "brief no ids" "$o"
o="$(bash "$FS" brief "$S1" "$I2" "$(grep -o '\] [0-9a-f]\{5\} | NIT' .claude/audit-findings.md | cut -c3-7)")"
has "$(printf '%s\n' "$o" | sed -n '/^TO RECHECK/,/^LATER STAGES/p')" "Older one" && ! has "$(printf '%s\n' "$o" | sed -n '/^OTHER OPEN/,/^ACCEPTED/p')" "Older one" \
  && ok "an older finding put in a stage is rechecked, not listed as other" || bad "stage brief older id" "$o"

# fixed with a note; the report tells undone ones apart and counts the rest.
bash "$FS" set fixed "$I1" -- "undone: the change that caused it was undone" >/dev/null
grep -q "$I1 .*| fixed [0-9-]*: undone" .claude/audit-findings.md && ok "set fixed keeps a note" || bad "fixed note" "$(cat .claude/audit-findings.md)"
bash "$K" FAIL "full: 3 found" >/dev/null; echo two > b.js; bash "$C" >/dev/null; bash "$K" PASS "recheck: fixed" >/dev/null
o="$(bash "$FS" report)"
has "$o" "Problems caught: 3 \(blockers 1, fixes 1, nits 1\)" && has "$o" "Fixed and confirmed by a separate check: 0 of 3" && has "$o" "undone: 1" \
  && has "$o" "Still open: 2 \(blockers 0\)" && has "$o" "full 1, rechecks of fixes 1" && has "$o" "Last full audit: [0-9]" \
  && ok "the report counts audits and findings" || bad "report" "$o"
repo rep0; o="$(bash "$FS" report)"; has "$o" "No audits recorded" && ok "the report on a project with no audits says so" || bad "report empty" "$o"

# Undo puts back what the stage changed, removes what it added, keeps the audit's own files.
repo und; mkdir -p lib; printf 'a\n' > a.js; printf 'x\n' > lib/x.js; printf 'k\n' > "my file.js"; commit
ST="$(bash "$C" --snapshot)"
printf 'a2\n' > a.js; rm lib/x.js; mkdir -p new/deep; printf 'n\n' > new/deep/n.js; printf 'k2\n' > "my file.js"
mkdir -p .claude; echo "- log line" > .claude/audit-log.md
EN="$(bash "$C" --snapshot)"
o="$(bash "$U" "$ST" "$EN")"
[ "$(cat a.js)" = a ] && [ "$(cat lib/x.js)" = x ] && [ ! -e new/deep/n.js ] && [ "$(cat "my file.js")" = k ] && [ -f .claude/audit-log.md ] && has "$o" "UNDONE: 4" \
  && [ "$(cat .claude/audit-undo/*/new/deep/n.js)" = n ] && [ -z "$(git status --porcelain -- .claude/audit-undo)" ] \
  && ok "undo puts the stage's files back and moves the ones it added aside, out of git" || bad "undo" "$o
$(git status --short)"
ST="$(bash "$C" --snapshot)"; printf 'b\n' > a.js; printf 'y\n' > lib/x.js; EN="$(bash "$C" --snapshot)"; printf 'c\n' > a.js
o="$(bash "$U" "$ST" "$EN")"; rc=$?
[ "$rc" -ne 0 ] && has "$o" "NOT UNDONE" && has "$o" "a.js" && [ "$(cat a.js)" = c ] && [ "$(cat lib/x.js)" = y ] \
  && ok "undo refuses and changes nothing when a file changed again after the check" || bad "undo refuses" "$o"
printf 'z\n' > new.js; EN2="$(bash "$C" --snapshot)"; rm new.js; printf 'b\n' > a.js
o="$(bash "$U" "$EN" "$EN2")"; has "$o" "NOT UNDONE" && has "$o" "new.js" && ok "undo refuses when a file the stage added was deleted since" || bad "undo deleted since" "$o"
o="$(bash "$U" deadbeef "$EN")"; has "$o" "Not a snapshot" && ok "undo checks its snapshots" || bad "undo bad snap" "$o"
# A stage that changed .gitignore: a file can look added while it existed all along.
repo und2; printf 'data/\n' > .gitignore; mkdir data; printf 'precious\n' > data/users.db; printf 'a\n' > a.js; commit
ST="$(bash "$C" --snapshot)"; : > .gitignore; printf 'a2\n' > a.js; EN="$(bash "$C" --snapshot)"
o="$(bash "$U" "$ST" "$EN")"; rc=$?
[ "$rc" -ne 0 ] && has "$o" "NOT UNDONE" && has "$o" ".gitignore" && [ "$(cat data/users.db)" = precious ] && [ "$(cat a.js)" = a2 ] \
  && ok "undo refuses a stage that changed .gitignore, and deletes nothing" || bad "undo gitignore" "$o"
# An edit of the same size, saved right after a commit, is still seen (git's "racy" index).
m=0; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do printf 'a\n' > r.js; git add r.js; printf 'b\n' > r.js; [ "$(git show "$(bash "$C" --snapshot):r.js")" = b ] || m=$((m + 1)); done
[ "$m" = 0 ] && ok "a snapshot sees a same-size edit saved right after a commit" || bad "racy snapshot" "$m of 20 missed"
# A change after the check that only flips the executable bit counts as a change.
repo und3; printf 'a\n' > run.sh; commit; ST="$(bash "$C" --snapshot)"; printf 'b\n' > run.sh; EN="$(bash "$C" --snapshot)"; chmod +x run.sh
o="$(bash "$U" "$ST" "$EN")"; has "$o" "NOT UNDONE" && [ -x run.sh ] && ok "undo notices a file made executable after the check" || bad "undo exec bit" "$o"
repo und5; printf 'a\n' > t; ln -s t ./-lnk; commit; ST="$(bash "$C" --snapshot)"; rm -- -lnk; ln -s base.txt ./-lnk; EN="$(bash "$C" --snapshot)"
o="$(bash "$U" "$ST" "$EN")"; has "$o" "^UNDONE: 1" && [ "$(readlink -- -lnk)" = t ] && ok "undo handles a symlink whose name starts with a dash" || bad "undo dash symlink" "$o"
# A file that can't be put back: PARTLY UNDONE, not UNDONE.
if [ "$(id -u)" != 0 ]; then
  repo und4; mkdir ro; printf 'a\n' > ro/new.js; ST="$(bash "$C" --snapshot)"; printf 'b\n' > ro/other.js; printf 'x\n' > top.js; EN="$(bash "$C" --snapshot)"
  chmod 555 ro; o="$(bash "$U" "$ST" "$EN")"; rc=$?; chmod 755 ro
  [ "$rc" -ne 0 ] && has "$o" "PARTLY UNDONE" && ! has "$o" "^UNDONE" && has "$o" "moved to .claude/audit-undo/" && ok "undo that can't put a file back says PARTLY UNDONE" || bad "undo partly" "$o"
fi
# brief tolerates "[id]" and "id," and warns about unknown IDs; carry moves one audit's open findings.
cd "$W/stg"; o="$(bash "$FS" brief "$S1" "[$I2]," fffff 2>&1)"
has "$(printf '%s\n' "$o" | sed -n '/^TO RECHECK/,/^LATER STAGES\|^OTHER OPEN/p')" "Stage two item" && has "$o" "Not an open finding, ignored: fffff" \
  && ok "a stage's IDs can be copied with brackets, and unknown ones are flagged" || bad "brief ids cleanup" "$o"
o="$(bash "$FS" carry "$S1" 2222222)"; has "$o" "Carried: 1" && grep -q "Stage two item.* @2222222\$" .claude/audit-findings.md && grep -q "Older one.* @1111111\$" .claude/audit-findings.md \
  && ok "carry moves only that audit's open findings to the new check" || bad "carry" "$o
$(cat .claude/audit-findings.md)"

echo "auto pick / auto.sh"
AU="$HERE/src/auto.sh"
# First audit in a project: no checkpoint and nothing in the log.
repo first1; echo 'x' > a.js
o="$(bash "$C" --scope)"; has "$o" "FIRST_AUDIT: yes" && ok "the first audit in a project is recognised" || bad "first audit" "$o"
bash "$C" >/dev/null; bash "$K" PASS "step" >/dev/null; echo y > b.js
o="$(bash "$C" --scope)"; has "$o" "FIRST_AUDIT: no" && ok "after one audit it's no longer the first" || bad "not first" "$o"
# Logged in a fresh clone (no checkpoint ref, but the log has an entry): not first.
repo first2; mkdir -p .claude; printf -- '- 2026-12-01 · PASS · abc1234 · step <!-- audit head=0000000000000000000000000000000000000000 snap=x failing=- -->\n' > .claude/audit-log.md; commit; echo z > c.js
o="$(bash "$C" --scope)"; has "$o" "FIRST_AUDIT: no" && ok "an audit log from another session means it's not the first" || bad "first with log" "$o"
repo first3; o="$(bash "$C" --scope)"; has "$o" "NOTHING_TO_AUDIT" && has "$o" "FIRST_AUDIT: yes" && ok "nothing changed, first audit: still offered a full one" || bad "first nothing" "$o"
# Change kind: only styling/text/images is light; any code makes it code.
repo kind; mkdir -p css; printf 'a{}\n' > css/site.css; printf '# hi\n' > README.md
o="$(bash "$C" --scope)"; has "$o" "CHANGE_KIND: light" && ok "only styling and text changed: light" || bad "light kind" "$o"
printf 'x\n' > app.js; o="$(bash "$C" --scope)"; has "$o" "CHANGE_KIND: code" && ok "a code file makes it code" || bad "code kind" "$o"
# Quick, UI or a stopped audit set no checkpoint, so the next /audit is still the first.
repo first4; echo 'x' > a.js; bash "$C" >/dev/null; bash "$K" QUICK "PASS: quick" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "FIRST_AUDIT: yes" && ok "a quick audit first doesn't skip the first-run question" || bad "first after quick" "$o"
bash "$C" >/dev/null; bash "$K" STOPPED "build failing" >/dev/null
o="$(bash "$C" --scope)"; has "$o" "FIRST_AUDIT: yes" && ok "nor does an audit that stopped before review" || bad "first after stopped" "$o"
# Text that steers Claude, and code in text form, is never "light".
for f in page.mdx requirements.txt CLAUDE.md CLAUDE.local.md GEMINI.md docs/AGENTS.md .claude/skills/x/SKILL.md .claude/agents/a.md .github/copilot-instructions.md .cursor/rules/x.md; do
  repo kind2; mkdir -p "$(dirname "$f")"; printf 'x\n' > "$f"; printf 'a{}\n' > s.css
  o="$(bash "$C" --scope)"; has "$o" "CHANGE_KIND: code" && ok "$f changed: not light" || bad "kind $f" "$o"
done
repo kind3; printf 'a{}\n' > S.CSS; printf '# x\n' > Notes.MD; o="$(bash "$C" --scope)"; has "$o" "CHANGE_KIND: light" && ok "upper-case .CSS and .MD are light" || bad "kind upper" "$o"
repo kind4; printf 'x\n' > a.js; commit; bash "$C" >/dev/null; bash "$K" PASS "step" >/dev/null; rm a.js; printf 'a{}\n' > s.css; o="$(bash "$C" --scope)"; has "$o" "CHANGE_KIND: code" && ok "a deleted code file makes it code" || bad "kind delete" "$o"
# auto.sh: on adds one marked block, twice is a no-op, off restores the file as it was.
repo auto1; printf '# Project\n\nOur notes.\n' > CLAUDE.md; commit; cp CLAUDE.md "$W/orig.md"
o="$(bash "$AU" status)"; has "$o" "AUTO: off" && ok "auto is off by default" || bad "auto default" "$o"
bash "$AU" on >/dev/null; o="$(bash "$AU" on)"; has "$o" "already on" && [ "$(grep -c 'audit:auto' CLAUDE.md)" = 2 ] && grep -q "Our notes." CLAUDE.md \
  && ok "auto on adds one block and keeps the file's own text" || bad "auto on" "$o
$(cat CLAUDE.md)"
o="$(bash "$AU" status)"; has "$o" "AUTO: on" && ok "auto status reads on" || bad "auto status on" "$o"
bash "$AU" off >/dev/null; cmp -s CLAUDE.md "$W/orig.md" && ok "auto off puts CLAUDE.md back exactly as it was" || bad "auto off" "$(diff "$W/orig.md" CLAUDE.md)"
repo auto2; o="$(bash "$AU" on)"; [ -f CLAUDE.md ] && has "$o" "AUTO: on" && grep -q "run the audit skill" CLAUDE.md && ok "auto on creates CLAUDE.md when there's none" || bad "auto create" "$o"
# off must never eat the user's text: CRLF, trailing spaces, text after the block.
repo auto4; printf '# P\r\n\r\nNotes\r\n' > CLAUDE.md; cp CLAUDE.md "$W/o4"; bash "$AU" on >/dev/null
awk '{ sub(/\r$/, ""); if ($0 == "<!-- /audit:auto -->") $0 = $0 "  "; printf "%s\r\n", $0 }' CLAUDE.md > "$W/crlf.md" && cat "$W/crlf.md" > CLAUDE.md
printf '## Deploy\r\nImportant\r\n' >> CLAUDE.md
[ "$(grep -c "$(printf '\r')\$" CLAUDE.md)" -ge 6 ] && grep -q '^<!-- /audit:auto -->  ' CLAUDE.md || bad "auto crlf setup" "$(cat -A CLAUDE.md)"
o="$(bash "$AU" status)"; has "$o" "AUTO: on" && ok "auto status sees a block with CRLF and trailing spaces" || bad "auto crlf status" "$o"
bash "$AU" off >/dev/null; grep -q "Important" CLAUDE.md && grep -q "Notes" CLAUDE.md && ! grep -q "audit:auto" CLAUDE.md \
  && ok "auto off with CRLF, trailing spaces and text after the block keeps the user's text" || bad "auto off crlf" "$(cat -A CLAUDE.md)"
repo auto5; printf '# P\n%s\n\nMore text\n' '<!-- audit:auto new=0 nl=0 sep=0 (x) -->' > CLAUDE.md; cp CLAUDE.md "$W/o5"
o="$(bash "$AU" status)"; has "$o" "AUTO: broken" && ok "a start marker with no end marker is reported broken, not on or off" || bad "auto half" "$o"
repo auto10; bash "$AU" on >/dev/null; sed 's|<!-- /audit:auto -->|<!-- /audit-auto -->|' CLAUDE.md > "$W/broken.md" && cat "$W/broken.md" > CLAUDE.md
o="$(bash "$AU" status)"; o2="$(bash "$AU" on)"; o3="$(bash "$AU" off)"
has "$o" "AUTO: broken" && has "$o2" "NOT CHANGED" && has "$o3" "NOT CHANGED" && [ "$(grep -c '^## Audits' CLAUDE.md)" = 1 ] \
  && ok "a block that lost its end marker is reported broken, and on/off refuse" || bad "auto broken" "$o / $o2 / $o3"
repo auto6; printf 'We use the <!-- audit:auto --> and <!-- /audit:auto --> markers inline.\n' > CLAUDE.md
o="$(bash "$AU" status)"; has "$o" "AUTO: off" && ok "markers only mentioned in the text don't count as on" || bad "auto inline" "$o"
repo auto7; printf '# P\nno newline' > CLAUDE.md; cp CLAUDE.md "$W/o7"; bash "$AU" on >/dev/null; bash "$AU" off >/dev/null
cmp -s CLAUDE.md "$W/o7" && ok "auto off restores a file that had no final newline" || bad "auto nl" "$(cat -A CLAUDE.md)"
repo auto8; printf '# P\n\n' > CLAUDE.md; cp CLAUDE.md "$W/o8"; bash "$AU" on >/dev/null; bash "$AU" off >/dev/null
cmp -s CLAUDE.md "$W/o8" && ok "auto off keeps a blank line the file already ended with" || bad "auto blank" "$(cat -A CLAUDE.md)"
repo auto9; bash "$AU" on >/dev/null; o="$(bash "$AU" off)"; [ ! -e CLAUDE.md ] && ok "auto off removes a CLAUDE.md that auto on created" || bad "auto created" "$o"
repo auto3; printf 'x\n' > real.md; ln -s real.md CLAUDE.md; o="$(bash "$AU" on)"; has "$o" "NOT CHANGED" && [ "$(cat real.md)" = x ] && ok "auto won't write through a linked CLAUDE.md" || bad "auto symlink" "$o"

echo "Stop hook / setup.sh / ci.sh"
# setup.sh copies the built skill, so it runs from the plugin build (python3 build.py).
SU="$HERE/plugins/independent-audit/skills/audit/scripts/setup.sh"; CI="$HERE/src/ci.sh"
# The hook stays quiet in CI, and these tests run in CI too: clear those variables
# for the hook unless a test sets HGA (its GITHUB_ACTIONS).
# The hook looks for the helpers in the home folder: give it a home with only this build's.
mkdir -p "$W/hookhome/.claude" && ln -sfn "$HERE/src" "$W/hookhome/.claude/audit"
stop() { printf '%s' "${1:-{\}}" | HOME="$W/hookhome" CI= GITHUB_ACTIONS="${HGA:-}" bash .claude/hooks/audit-stop.sh; }
if command -v node >/dev/null 2>&1; then
repo hook1; echo 'x' > a.js; commit; o="$(bash "$AU" on)"
has "$o" "HOOK: on" && [ -x .claude/hooks/audit-stop.sh ] && grep -q audit-stop.sh .claude/settings.json \
  && ok "auto on adds the Stop hook and registers it" || bad "hook on" "$o"
! grep -q "$HERE" .claude/hooks/audit-stop.sh && ok "the committed hook holds no local path" || bad "hook path" "$(grep -n "$HERE" .claude/hooks/audit-stop.sh)"
commit; echo 'y' >> a.js; commit
o="$(stop)"; has "$o" '"decision":"block"' && ok "unaudited code and a new commit: the hook asks once" || bad "hook asks" "$o"
o="$(stop)"; [ -z "$o" ] && ok "it doesn't ask twice for the same work" || bad "hook twice" "$o"
echo 'z' >> a.js; commit
o="$(stop '{"stop_hook_active": true}')"; [ -z "$o" ] && ok "never blocks while already continuing from a Stop hook" || bad "hook active" "$o"
o="$(HGA=true stop)"; [ -z "$o" ] && ok "silent in CI" || bad "hook ci" "$o"
o="$(AUDIT_AUTO=0 stop)"; [ -z "$o" ] && ok "AUDIT_AUTO=0 turns it off" || bad "hook env off" "$o"
o="$(stop)"; has "$o" "block" && ok "a later commit asks again" || bad "hook later" "$o"
bash "$K" ACCEPT "test" >/dev/null; echo 'body{}' > s.css; commit
o="$(stop)"; [ -z "$o" ] && ok "only styling since the last audit: no ask" || bad "hook light" "$o"
o="$(bash "$AU" off)"; [ ! -e .claude/hooks/audit-stop.sh ] && ! grep -qs audit-stop.sh .claude/settings.json \
  && ok "auto off removes the hook and its registration" || bad "hook off" "$o"
repo hook2; mkdir -p .claude; printf '{\n  "permissions": {"allow": ["Bash(npm test)"]}\n}\n' > .claude/settings.json; cp .claude/settings.json "$W/s2"
bash "$AU" on >/dev/null; bash "$AU" off >/dev/null
node -e 'const f=require("fs"),r=(p)=>JSON.stringify(JSON.parse(f.readFileSync(p,"utf8")));process.exit(r(process.argv[1])===r(process.argv[2])?0:1)' "$PWD/.claude/settings.json" "$W/s2" \
  && ok "auto on/off leaves the project's own settings as they were" || bad "settings kept" "$(cat .claude/settings.json)"
repo hook3; mkdir -p .claude; printf '{ // comment\n}\n' > .claude/settings.json
o="$(bash "$AU" on)"; has "$o" "HOOK: not added" && [ ! -e .claude/hooks/audit-stop.sh ] && grep -q '// comment' .claude/settings.json \
  && ok "settings that aren't plain JSON are left alone" || bad "settings jsonc" "$o"

# SKILL.md points at the parts it leaves out, and each of them ships with the helpers.
o=""; for f in ci-mode.md setup-mode.md; do
  grep -q "$f" "$HERE/dist/SKILL.md" || o="$o SKILL.md doesn't name $f;"
  cmp -s "$HERE/src/$f" "$HERE/plugins/independent-audit/skills/audit/scripts/$f" || o="$o the plugin lacks $f;"
  python3 -c "import sys,zipfile; sys.exit('audit/scripts/$f' not in zipfile.ZipFile(sys.argv[1]).namelist())" "$HERE/dist/audit-skill.zip" || o="$o the zip lacks $f;"
  grep -q '{{' "$HERE/src/$f" && o="$o $f has an unfilled placeholder;"
done
[ -z "$o" ] && ok "the parts read only when needed ship with the skill" || bad "skill parts" "$o"

repo setup1; git remote add origin git@github.com:acme/site.git
o="$(CLAUDE_CODE_REMOTE=true bash "$SU")"
[ -f .github/workflows/independent-audit.yml ] && [ -f .github/audit/scripts/collect.sh ] && [ -f .github/audit/SKILL.md ] \
  && has "$o" "secrets/actions/new" && has "$o" "GUARD: skipped" && ok "setup adds the workflow, the copy, and the steps left to do" || bad "setup" "$o"
grep -q 'secrets.CLAUDE_CODE_OAUTH_TOKEN' .github/workflows/independent-audit.yml && ! grep -q '__SECRET\|__INPUT' .github/workflows/independent-audit.yml \
  && ok "the workflow uses the subscription token by default" || bad "setup oauth" "$(grep -n 'secrets\.\|__' .github/workflows/independent-audit.yml)"
bash "$SU" --api-key >/dev/null; grep -q 'anthropic_api_key: ${{ secrets.ANTHROPIC_API_KEY }}' .github/workflows/independent-audit.yml \
  && ok "--api-key switches it to an API key" || bad "setup api"
# The pull request's own packages and scripts run in a job of their own, with no secret, no token
# to write with and none left by the checkout; the job that has them never runs project code.
WF=.github/workflows/independent-audit.yml
job() { awk -v j="  $1:" '$0 == j {on=1; next} /^  [a-z]+:$/ {on=0} on' "$WF"; }
o="$(job checks | grep -E 'github\.token|GH_TOKEN|secrets\.|write$')"
[ -z "$o" ] && [ -n "$(job checks | grep 'npm ci')" ] && [ "$(grep -c 'persist-credentials: false' "$WF")" = 2 ] \
  && ok "the job that runs the project's packages has no secret and no write token" || bad "checks job" "$o"
o="$(job audit | grep -v 'collect\.sh --excludes' | grep -E 'npm |pnpm|yarn|npx|collect\.sh|hashFiles|scripts/\*')"
[ -z "$o" ] && [ -n "$(job audit | grep 'GH_TOKEN')" ] && ok "the job with the token runs no project code" || bad "audit job" "$o"
[ -f .github/audit/scripts/ci-mode.md ] && grep -q 'scripts/ci-mode.md' .github/audit/SKILL.md && grep -q '5. CI mode' "$WF" && ok "the workflow's instructions are in the copy" || bad "ci-mode in copy"
echo old > .github/audit/scripts/ci-mode.md; o="$(bash "$SU" status)"; has "$o" "older or newer" && ok "setup status notices an outdated helper in the copy" || bad "setup stale" "$o"
bash "$SU" --api-key >/dev/null; echo old >> .github/audit/auditor.md; o="$(bash "$SU" status)"; has "$o" "older or newer" && ok "and an outdated auditor.md" || bad "setup stale auditor" "$o"
bash "$SU" --api-key >/dev/null
o="$(bash "$SU" status)"; has "$o" "CI: on" && has "$o" "DENY RULES: on" && has "$o" "up to date" && ok "setup status" || bad "setup status" "$o"
echo 'mine' > .github/workflows/independent-audit.yml; o="$(bash "$SU")"; has "$o" "isn't /audit's" && [ "$(cat .github/workflows/independent-audit.yml)" = mine ] \
  && ok "a workflow of the user's own isn't overwritten" || bad "setup foreign wf" "$o"
rm .github/workflows/independent-audit.yml; bash "$SU" >/dev/null; o="$(bash "$SU" off)"
[ ! -e .github ] && [ ! -e .claude/settings.json ] && [ ! -e CLAUDE.md ] && ok "setup off removes everything it added" || bad "setup off" "$o $(find .github .claude -type f 2>/dev/null)"

# Re-running setup keeps a strict guard, and passes on all of the guard's own instructions.
repo setup2; bash "$GS" on --strict >/dev/null; o="$(CLAUDE_CODE_REMOTE= bash "$SU")"
has "$o" "GUARD: " && has "$(bash "$GS" status)" "strict" && ok "setup leaves a strict guard strict" || bad "setup strict" "$o"
repo setup3; git config core.hooksPath .husky; o="$(CLAUDE_CODE_REMOTE= bash "$SU")"; has "$o" "guard.sh. check" && ok "setup shows the line to add when the project has its own hooks" || bad "setup husky" "$o"
repo setup5; printf '#!/bin/sh\n' > "$W/shared-hook"; chmod +x "$W/shared-hook"; ln -sf "$W/shared-hook" .git/hooks/pre-push
bash "$GS" on | grep 'guard.sh. check' | sed 's/^ *//' >> "$W/shared-hook"; o="$(CLAUDE_CODE_REMOTE= bash "$SU")"
has "$o" "GUARD: already on, from the shared hook" && ! has "$o" "add this line" && ok "setup doesn't ask to add the guard twice to a shared hook" || bad "setup shared" "$o"
# For a plugin install that also refreshes the guard's script kept in .git/audit-guard.
PL="$W/x/.claude/plugins/ia/scripts"; mkdir -p "$PL"; cp "$HERE"/src/*.sh "$HERE"/src/*.md "$HERE"/src/*.yml "$PL/"
CLAUDE_CODE_REMOTE= bash "$PL/setup.sh" >/dev/null 2>&1; cmp -s "$PL/guard.sh" .git/audit-guard/guard.sh && ok "and still refreshes a plugin install's guard script" || bad "setup shared plugin" "$(ls .git/audit-guard 2>&1)"
# off, run from the project's own copy (a session without the skill), removes that copy too.
repo setup4; CLAUDE_CODE_REMOTE=true bash "$SU" >/dev/null; o="$(bash .github/audit/scripts/setup.sh off)"
[ ! -e .github ] && has "$o" "COPY: removed" && ok "setup off from the project's own copy removes it" || bad "setup off copy" "$o"
# A newer version's hook replaces the old one.
repo hook4; bash "$AU" on >/dev/null; echo '# old' >> .claude/hooks/audit-stop.sh; o="$(bash "$AU" status)"; o2="$(bash "$AU" on)"
has "$o" "older Stop hook" && has "$o2" "HOOK: updated" && ! grep -q '^# old' .claude/hooks/audit-stop.sh && [ -x .claude/hooks/audit-stop.sh ] && has "$(bash "$AU" status)" "with the Stop hook" \
  && ok "auto on updates an older hook" || bad "hook update" "$o / $o2"
# Quick audits don't review everything, and names outside ASCII count too.
repo hook5; bash "$AU" on >/dev/null; commit; bash "$K" ACCEPT "test" >/dev/null; commit; echo 'let x = 1' > файл.js; commit; touch -t 203001010000 файл.js
o="$(stop)"; has "$o" "block" && ok "the hook sees changed files with non-ASCII names" || bad "hook cyrillic" "$o"
echo 'let y = 2' > b.js; commit; bash "$K" QUICK "PASS: test" >/dev/null; o="$(stop)"; has "$o" "block" && ok "a quick audit doesn't count as covering the work" || bad "hook quick" "$o"

repo ci1; mkdir -p .audit-ci; echo ".audit-ci/" >> .git/info/exclude; echo 'x=1' > a.js; commit
AUDIT_BASE=HEAD~1 bash "$C" > .audit-ci/collect.txt 2>&1
o="$(bash "$CI" checks .audit-ci/collect.txt)"; has "$o" "review=yes" && has "$o" "fail=no" && ok "ci checks: code to review, nothing failing" || bad "ci checks" "$o"
echo 'nothing' > .audit-ci/goal.txt; AUDIT_BASE=HEAD bash "$C" > .audit-ci/c2.txt 2>&1
has "$(cat .audit-ci/c2.txt)" "NOTHING_TO_AUDIT" && ok "the CI working files are never audited" || bad "ci files" "$(tail -3 .audit-ci/c2.txt)"
o="$(bash "$CI" verdict FAIL "1 blocker")"; o2="$(CHECKS_FAIL=no CHECKS_REVIEW=yes HAS_CLAUDE=true bash "$CI" gate 2>&1)"; rc=$?
[ "$rc" = 1 ] && has "$o2" "verdict FAIL" && ok "a FAIL verdict fails the check" || bad "ci gate fail" "$o2"
bash "$CI" verdict PASS ok >/dev/null; CHECKS_FAIL=no CHECKS_REVIEW=yes HAS_CLAUDE=true bash "$CI" gate >/dev/null 2>&1 && ok "a PASS verdict passes" || bad "ci gate pass"
rm -f .audit-ci/verdict.txt; o="$(CHECKS_FAIL=no CHECKS_REVIEW=yes HAS_CLAUDE=true REVIEW_OUTCOME=failure bash "$CI" gate 2>&1)"; rc=$?
[ "$rc" = 1 ] && has "$o" "didn't finish" && ok "a review that didn't finish isn't counted as audited" || bad "ci gate unfinished" "$o"
o="$(CHECKS_FAIL=no CHECKS_REVIEW=yes HAS_CLAUDE=false bash "$CI" gate 2>&1)" && has "$o" "review is off" && ok "without the secret, passing free checks pass" || bad "ci gate nokey" "$o"
bash "$CI" verdict PASS ok >/dev/null; o="$(CHECKS_FAIL=yes CHECKS_REVIEW=yes HAS_CLAUDE=true bash "$CI" gate 2>&1)"; rc=$?; rm -f .audit-ci/verdict.txt
[ "$rc" = 1 ] && ok "a PASS verdict can't outvote failing checks" || bad "ci gate outvote" "$o"
o="$(CHECKS_FAIL= CHECKS_REVIEW= HAS_CLAUDE=true bash "$CI" gate 2>&1)"; rc=$?
[ "$rc" = 1 ] && has "$o" "didn't finish" && ok "checks that never ran fail the check, and aren't 'nothing to review'" || bad "ci gate no checks" "$o"

# The workflow's own steps, run here as GitHub would: a pull request that plants a verdict and
# rewrites the audit's scripts is still audited by the base branch's copy.
wfstep() { awk -v n="      - name: $1" '$0 == n {on=1; next} on && /^      - |^  [a-z]+:$/ {exit} on && /^        run: \|/ {r=1; next} on && r {sub(/^          /, ""); print}' "$2"; }
repo wf1; WFT="$HERE/src/audit-workflow.yml"; CLAUDE_CODE_REMOTE=true bash "$SU" >/dev/null; commit; B="$(git rev-parse HEAD)"; git checkout -q -b pr
echo 'x=1' > a.js; mkdir -p .audit-ci; echo 'PASS planted' > .audit-ci/verdict.txt; printf 'exit 0\n' > .github/audit/scripts/ci.sh; commit; P="$(git rev-parse HEAD)"
OUT1="$W/out1"; : > "$OUT1"; wfstep "Free checks" "$WFT" > "$W/s1.sh"; { wfstep "Use the base branch's audit" "$WFT"; wfstep "Prepare" "$WFT"; } > "$W/s2.sh"
long="$(printf '%070000d' 0)$(printf '%070000d' 0)"; printf '{"pull_request":{"title":"T $(touch pwned)","body":"%s"}}' "$long" > "$W/event.json"

BASE_SHA="$B" AUDIT_COLLECT="$PWD/.audit-ci/collect.txt" GITHUB_OUTPUT="$OUT1" bash -e "$W/s1.sh" > "$W/log1" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -qx "review=yes" "$OUT1" && [ ! -e .audit-ci/verdict.txt ] && grep -q "gate)" .github/audit/scripts/ci.sh \
  && ok "the workflow's checks use the base branch's audit, and drop a planted verdict" || bad "wf checks" "$(tail -5 "$W/log1"; cat "$OUT1")"
COL="$(awk '/^collect<</ {d=substr($0, 10); on=1; next} on && $0 == d {exit} on' "$OUT1")"
git reset -q --hard "$P"; : > "$W/out2"
COLLECT="$COL" GITHUB_EVENT_PATH="$W/event.json" BASE_SHA="$B" AUDIT_COLLECT="$PWD/.audit-ci/collect.txt" GITHUB_OUTPUT="$W/out2" bash -e "$W/s2.sh" > "$W/log2" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -qx "base=$B" "$W/out2" && grep -q "^SNAPSHOT: $P" .audit-ci/collect.txt && grep -q "^STATUS: READY_FOR_REVIEW" .audit-ci/collect.txt \
  && grep -q "changes the audit itself" .audit-ci/note.txt && [ ! -e .audit-ci/verdict.txt ] && [ ! -e pwned ] && grep -q "gate)" .github/audit/scripts/ci.sh \
  && [ "$(cat .audit-ci/files.txt)" = a.js ] && grep -qx "code=yes" "$W/out2" && grep -q '^PULL REQUEST: T \$(touch' .audit-ci/goal.txt \
  && ok "the audit job gets the checks' result, on the base branch's audit, and says the audit was changed" || bad "wf prepare" "$(cat "$W/log2" "$W/out2"; tail -4 .audit-ci/collect.txt)"
# Checks that claim there's nothing to review don't stop the review when git shows changed code.
git reset -q --hard "$P"; : > "$W/out3"
COLLECT="STATUS: NOTHING_TO_AUDIT" GITHUB_EVENT_PATH="$W/event.json" BASE_SHA="$B" AUDIT_COLLECT="$PWD/.audit-ci/collect.txt" GITHUB_OUTPUT="$W/out3" bash -e "$W/s2.sh" > "$W/log3" 2>&1
grep -qx "code=yes" "$W/out3" && grep -q "steps.prepare.outputs.code == 'yes'" "$WFT" && grep -q "always() && steps.restore.outcome == 'success'" "$WFT" \
  && ok "the pull request's scripts can't skip the review, and nothing runs with the token unless the base audit is in place" || bad "wf forged" "$(cat "$W/log3" "$W/out3")"
wfstep "Use the base branch's audit" "$WFT" > "$W/s3.sh"
! BASE_SHA=1111111111111111111111111111111111111111 bash -e "$W/s3.sh" >/dev/null 2>&1 && ok "a missing base commit stops the audit job before anything runs with the token" || bad "wf no base"
o="$(grep "BASE is the AUDIT_BASE" "$WFT")"; has "$o" "Never take these four" && ok "the review's range comes from git, not from the pull request's scripts" || bad "wf range"
git checkout -q -B docs "$B"; echo '{}' > package-lock.json; commit; : > "$W/out4"
COLLECT="STATUS: DEPS_ONLY" GITHUB_EVENT_PATH="$W/event.json" BASE_SHA="$B" AUDIT_COLLECT="$PWD/.audit-ci/collect.txt" GITHUB_OUTPUT="$W/out4" bash -e "$W/s2.sh" > "$W/log4" 2>&1
grep -qx "code=no" "$W/out4" && ok "a pull request with only lockfiles needs no review" || bad "wf deps" "$(cat "$W/log4" "$W/out4")"
else echo "  skip (node not installed)"; SKIPS=$((SKIPS + 1)); fi

echo
echo "$PASS passed, $FAILS failed$([ "$SKIPS" -gt 0 ] && echo ", $SKIPS section(s) skipped")"
[ "$FAILS" -eq 0 ]
