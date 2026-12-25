#!/usr/bin/env bash
# audit/collect.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Takes a snapshot of the project, works out what changed since the last audit,
# runs the project's own checks (typecheck, lint, tests, build) and scans the
# new lines for leaked secrets and leftovers. It never edits your files itself,
# but your project's own check scripts may (build output, lint --fix).
# Works with macOS bash 3.2 and Linux.
#
# Usage: collect.sh             changes since the last audit (step, quick, deep)
#        collect.sh --full      the whole project
#        collect.sh --recheck   like a step audit, but compared with the last audit of any
#                               verdict, so a recheck reviews just the fixes made since
#        collect.sh --scope     size and kind of the changes only, no checks (to pick the audit)
#        collect.sh --snapshot  print a snapshot commit of the current state
#        collect.sh --excludes  print the paths audits leave out (used by the guard)
# Env:   AUDIT_BASE=<commit>    review from this commit instead of the checkpoint
#        AUDIT_DEPS=1           check dependencies and stack config even if unchanged
#        AUDIT_SKIP_BUILD=1     skip the build script
#        AUDIT_TIMEOUT=240      seconds before a check is stopped
set -u

MODE=step
case "${1:-}" in
  "") ;;
  --full) MODE=full ;;
  --recheck) MODE=recheck ;;
  --scope) MODE=scope ;;
  --snapshot) MODE=snapshot ;;
  --excludes) MODE=excludes ;;
  *) echo "usage: collect.sh [--full | --recheck | --scope | --snapshot | --excludes]"; exit 1 ;;
esac

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "STATUS: NOT_A_GIT_REPO"; exit 2; }
cd "$ROOT" || exit 2

# Same output whatever the user's git config (colours, quoted paths, pagers,
# external diff tools, missing a/ b/ prefixes).
g() { git -c core.quotePath=false -c color.ui=never -c core.pager=cat "$@"; }
DIFF=(--no-color --no-ext-diff --no-textconv --no-renames --src-prefix=a/ --dst-prefix=b/)
DIFF_SHOWN="git -c core.quotePath=false diff --no-color --no-ext-diff --no-textconv --no-renames"

# Checkpoint: one per worktree and branch, local only, never pushed.
BR="$(git symbolic-ref -q --short HEAD 2>/dev/null || true)"
if [ -n "$BR" ]; then REF="refs/worktree/audit/branch/$(printf '%s' "$BR" | sed 's/%/%25/g; s|/|%2F|g')"
else REF="refs/worktree/audit/detached"; fi
LOG=".claude/audit-log.md"       # committed with the work; browser sessions read it
PENDING="$(git rev-parse --git-path audit-pending)"
TMP="$(mktemp -d 2>/dev/null || mktemp -d -t audit)"
CUR_PID=""; CUR_WD=""
cleanup() {
  [ -n "$CUR_WD" ] && kill -TERM -- "-$CUR_WD" 2>/dev/null
  if [ -n "$CUR_PID" ]; then
    kill -TERM -- "-$CUR_PID" 2>/dev/null; sleep 1; kill -KILL -- "-$CUR_PID" 2>/dev/null
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# Never worth reviewing: lockfiles, build output, media, minified code, and /audit's own files.
EXCL=(
  ':(exclude,glob)**/package-lock.json' ':(exclude,glob)**/pnpm-lock.yaml'
  ':(exclude,glob)**/yarn.lock' ':(exclude,glob)**/bun.lock' ':(exclude,glob)**/bun.lockb'
  ':(exclude,glob)**/dist/**' ':(exclude,glob)**/build/**' ':(exclude,glob)**/.next/**'
  ':(exclude,glob)**/.wrangler/**' ':(exclude,glob)**/node_modules/**' ':(exclude,glob)**/coverage/**'
  ':(exclude,glob)**/*.min.js' ':(exclude,glob)**/*.min.css' ':(exclude,glob)**/*.map'
  ':(exclude).claude/audit-log.md' ':(exclude).claude/audit-findings.md' ':(exclude).claude/audit-rules.md' ':(exclude).claude/.gitattributes'
  ':(exclude,glob).claude/skills/audit/**' ':(exclude).claude/agents/auditor.md'
  ':(exclude,glob).github/audit/**' ':(exclude).claude/hooks/audit-stop.sh' ':(exclude,glob).audit-ci/**'
)
for ext in png jpg jpeg gif webp avif ico svg pdf woff woff2 ttf otf mp4 mov mp3 wav zip gz; do
  EXCL+=(":(exclude,glob)**/*.$ext")
done
# The secret scan also reads build output and minified code (keys get baked into
# committed dist/ folders); it skips only lockfiles, installed packages, media and
# /audit's own files.
SCAN_EXCL=()
for x in "${EXCL[@]}"; do
  case "$x" in *'/dist/**'|*'/build/**'|*'/.next/**'|*'/.wrangler/**'|*'/coverage/**'|*'.min.js'|*'.min.css'|*'.map') ;; *) SCAN_EXCL+=("$x") ;; esac
done

# ---------- snapshot ----------
# A commit of the current state (including new files that aren't gitignored),
# built in a temporary index so your real index and files are untouched.
snapshot() {
  local idx="$TMP/index" real tree
  real="$(git rev-parse --git-path index)"
  # -p keeps the index's time: a newer copy makes git miss a same-size edit made just before.
  [ -f "$real" ] && cp -p "$real" "$idx"
  # No exclude list here: git refuses one that names gitignored folders (dist/,
  # .claude/...). Exclusions are applied when diffing instead.
  if ! GIT_INDEX_FILE="$idx" git add -A -- . >"$TMP/add.err" 2>&1; then
    cat "$TMP/add.err" >&2; return 1
  fi
  tree="$(GIT_INDEX_FILE="$idx" git write-tree)" || return 1
  if git rev-parse -q --verify HEAD >/dev/null; then set -- -p HEAD; else set --; fi
  GIT_AUTHOR_NAME=audit GIT_AUTHOR_EMAIL=audit@localhost \
  GIT_COMMITTER_NAME=audit GIT_COMMITTER_EMAIL=audit@localhost \
    git commit-tree --no-gpg-sign "$@" -m "audit snapshot" "$tree"
}

if [ "$MODE" = excludes ]; then printf '%s\n' "${EXCL[@]}"; exit 0; fi
# A new audit starts: an older audit's unfinished record can't be logged any more.
case "$MODE" in step|recheck|full) rm -f "$PENDING" ;; esac
SNAP="$(snapshot)" || { echo "STATUS: SNAPSHOT_FAILED (see the git error above)"; exit 1; }
if [ "$MODE" = snapshot ]; then echo "$SNAP"; exit 0; fi

# ---------- base: where the last audit ended ----------
is_anc() { git merge-base --is-ancestor "$1" "$2" 2>/dev/null; }
field() { printf '%s\n' "$1" | sed -n "s/.*<!-- audit .*$2=\([^ ]*\).*-->.*/\1/p"; }
log_rev() { awk '{a[NR]=$0} END{for (i=NR; i>0; i--) print a[i]}' "$LOG"; }

EMPTY_TREE="$(git hash-object -t tree /dev/null)"
HAS_HEAD=0; git rev-parse -q --verify HEAD >/dev/null && HAS_HEAD=1
BASE=""; BASE_NOTE=""; BASE_ENTRY=""

if [ "$MODE" = full ]; then
  BASE="$EMPTY_TREE"; BASE_NOTE="FULL AUDIT - the whole project"
elif [ -n "${AUDIT_BASE:-}" ]; then
  BASE="$(git rev-parse -q --verify "${AUDIT_BASE}^{commit}" 2>/dev/null)" \
    || { echo "STATUS: BAD_AUDIT_BASE ($AUDIT_BASE is not a commit here)"; exit 1; }
  BASE_NOTE="from $AUDIT_BASE, as asked"
else
  # 1. This worktree's checkpoint, if it's on the current line of history.
  R="$(git rev-parse -q --verify "$REF" 2>/dev/null || true)"
  if [ -n "$R" ]; then
    P="$(git rev-parse -q --verify "$R^1" 2>/dev/null || true)"
    if [ -z "$P" ] || { [ "$HAS_HEAD" = 1 ] && is_anc "$P" HEAD; }; then
      BASE="$R"; BASE_NOTE="last audit checkpoint"
      [ -f "$LOG" ] && BASE_ENTRY="$(grep -F "snap=$R" "$LOG" | tail -n 1)"
    fi
  fi
  # 2. The audit log (works in a fresh clone, e.g. a browser session).
  if [ -z "$BASE" ] && [ "$HAS_HEAD" = 1 ] && [ -f "$LOG" ]; then
    while IFS= read -r line; do
      case "$line" in *"<!-- audit "*) ;; *) continue ;; esac
      case "$line" in *" · PASS · "*|*" · NOTES · "*|*" · ACCEPT · "*) ;; *) continue ;; esac
      h="$(field "$line" head)"
      [ -n "$h" ] && git cat-file -e "$h^{commit}" 2>/dev/null && is_anc "$h" HEAD || continue
      BASE="$h"; BASE_NOTE="last audit in $LOG (commit ${h:0:7})"; BASE_ENTRY="$line"
      break
    done <<EOF
$(log_rev)
EOF
  fi
  # 3. Nothing recorded.
  if [ -z "$BASE" ]; then
    if git rev-parse -q --verify HEAD~1 >/dev/null; then
      BASE="$(git rev-parse HEAD~1)"
      BASE_NOTE="no checkpoint found - covering the last commit + uncommitted work"
    elif [ "$HAS_HEAD" = 1 ]; then
      BASE="$(git rev-parse HEAD)"
      BASE_NOTE="no checkpoint found - covering uncommitted work since the first commit"
    else
      BASE="$EMPTY_TREE"; BASE_NOTE="no commits yet - everything is new"
    fi
  fi
fi

# First audit in this project: no checkpoint, and nothing in the audit log
# except audits that never set one (quick, UI, stopped before review).
FIRST_AUDIT=no
case "$BASE_NOTE" in "no checkpoint found"*|"no commits yet"*)
  { [ -f "$LOG" ] && grep '<!-- audit ' "$LOG" | grep -qvE ' · (QUICK|UI|STOPPED) · '; } || FIRST_AUDIT=yes ;;
esac

# Recheck: the last audit that reviewed code (PASS, NOTES or FAIL) on this line of
# history. A recheck is ready when that is the newest audit (not followed by one
# that STOPPED before review) and some of its findings are still open.
RB=""; RB_SNAP=""; RB_LINE=""; RECHECK_READY="no (no earlier audit to recheck)"
if [ "$MODE" = recheck ] || [ "$MODE" = scope ]; then
  if [ "$HAS_HEAD" = 1 ] && [ -f "$LOG" ]; then
    while IFS= read -r line; do
      case "$line" in *"<!-- audit "*) ;; *) continue ;; esac
      case "$line" in *" · QUICK · "*|*" · UI · "*|*" · ACCEPT · "*) continue ;; esac
      s="$(field "$line" snap)"; h="$(field "$line" head)"
      case "$line" in *" · PARTIAL · "*" · recheck:"*)
        # A recheck that didn't cover everything. An explicit recheck starts from the same
        # audit again; picking automatically (--scope), the new work needs a step audit.
        if [ "$MODE" = scope ] && { [ -z "$h" ] || [ "$h" = none ] || { git cat-file -e "$h^{commit}" 2>/dev/null && is_anc "$h" HEAD; }; }; then
          RECHECK_READY="no (the last recheck found work it doesn't cover - run a step audit)"; break
        fi
        continue ;;
      esac
      if [ -n "$h" ] && [ "$h" != none ] && ! { git cat-file -e "$h^{commit}" 2>/dev/null && is_anc "$h" HEAD; }; then
        continue   # an audit on another line of history
      fi
      case "$line" in *" · STOPPED · "*" · recheck:"*) continue ;; esac   # a recheck that stopped: the one before it still counts
      case "$line" in *" · PARTIAL · "*)
        RECHECK_READY="no (the last audit didn't cover everything - run a step audit)"; break ;;
      esac
      case "$line" in *" · STOPPED · "*)
        RECHECK_READY="no (the last audit stopped before any review - run a step audit)"; break ;;
      esac
      RB_SNAP="$s"; RB_LINE="$line"
      if [ -n "$s" ] && git cat-file -e "$s^{commit}" 2>/dev/null; then RB="$s"
      elif [ -n "$h" ] && [ "$h" != none ]; then RB="$h"
      fi
      break
    done <<EOF
$(log_rev)
EOF
  fi
  if [ -n "$RB" ]; then
    T="@$(printf '%s' "$RB_SNAP" | cut -c1-7)"
    NREC=0
    # Tagged with that audit, or untagged (recorded before findings had tags).
    [ -f .claude/audit-findings.md ] && NREC="$(grep -E '^- \[ \] ' .claude/audit-findings.md | grep -cE -- " $T\$| found [0-9-]+\$" || true)"
    NACC=0
    [ -f .claude/audit-findings.md ] && NACC="$(grep -E '^- \[~\] ' .claude/audit-findings.md | grep -cE -- " $T( [|]|\$)" || true)"
    if [ "$NREC" -gt 0 ]; then RECHECK_READY="yes ($NREC open from the last audit, snapshot ${RB_SNAP:0:7})"
    else
      case "$RB_LINE" in
        *" · FAIL · "*) [ "$NACC" -gt 0 ] && RECHECK_READY="yes (the last audit failed, but its findings were all accepted - a recheck reviews only what changed since)" ;;
      esac
      case "$RECHECK_READY" in yes*) ;; *) RECHECK_READY="no (no open findings from the last audit)" ;; esac
    fi
  fi
  if [ "$MODE" = recheck ]; then
    case "$RECHECK_READY" in
      yes*) [ -n "${AUDIT_BASE:-}" ] || { BASE="$RB"; BASE_NOTE="recheck - only what changed since the last audit (${RB:0:7})"; } ;;
      *) echo "RECHECK_READY: $RECHECK_READY"; echo "STATUS: NOTHING_TO_RECHECK"; exit 0 ;;
    esac
  fi
fi

# Findings still open from earlier audits (.claude/audit-findings.md).
FINDINGS=".claude/audit-findings.md"
OPENF=0; OPENB=0
if [ -f "$FINDINGS" ]; then
  OPENF="$(grep -c '^- \[ \] ' "$FINDINGS" || true)"
  OPENB="$(grep -cE '^- \[ \] [0-9a-f]{5} [|] BLOCKER [|] ' "$FINDINGS" || true)"
fi
NRULES=0
[ -f .claude/audit-rules.md ] && NRULES="$(grep -cE '^- \[[a-z0-9-]+\] ' .claude/audit-rules.md || true)"

# ---------- scope ----------
g diff "${DIFF[@]}" --name-status "$BASE" "$SNAP" -- . "${EXCL[@]}" > "$TMP/changed"
g diff "${DIFF[@]}" --numstat "$BASE" "$SNAP" -- . "${EXCL[@]}" > "$TMP/numstat"
TOTAL="$(awk -F'\t' '{a += ($1=="-"?0:$1) + ($2=="-"?0:$2)} END{print a+0}' "$TMP/numstat")"
NFILES="$(wc -l < "$TMP/changed" | tr -d ' ')"
g diff "${DIFF[@]}" --name-only "$BASE" "$SNAP" -- ':(glob)**/package-lock.json' ':(glob)**/pnpm-lock.yaml' \
  ':(glob)**/yarn.lock' ':(glob)**/bun.lock' ':(glob)**/bun.lockb' > "$TMP/locks"
# Changed files left out of the review (build output, lockfiles, media, minified
# code). Named, so real code in a folder that happens to be called build/ isn't
# skipped unnoticed, and still scanned for secrets.
g diff "${DIFF[@]}" --name-only "$BASE" "$SNAP" -- . ':(exclude).claude/audit-log.md' ':(exclude).claude/audit-findings.md' \
  ':(exclude).claude/audit-rules.md' ':(exclude).claude/.gitattributes' ':(exclude,glob).claude/skills/audit/**' \
  ':(exclude).claude/agents/auditor.md' ':(exclude,glob).github/audit/**' ':(exclude).claude/hooks/audit-stop.sh' ':(exclude,glob).audit-ci/**' > "$TMP/everything"
awk -F'\t' 'FILENAME == ARGV[1] { kept[$NF] = 1; next } !($0 in kept)' "$TMP/changed" "$TMP/everything" > "$TMP/leftout"
NOUT="$(wc -l < "$TMP/leftout" | tr -d ' ')"
# Nothing to review, but something changed (lockfiles, build output, media): the
# free checks, the scans and the package check still run.
DEPS_ONLY=0; [ "$NFILES" -eq 0 ] && [ "$NOUT" -gt 0 ] && DEPS_ONLY=1

# A recheck after which nothing at all changed: no review needed, but it can
# still be logged (e.g. every finding of a failed audit was accepted).
if [ "$NFILES" -eq 0 ] && [ "$DEPS_ONLY" = 0 ] && [ "$MODE" = recheck ]; then
  { echo "snap=$SNAP"; echo "ref=$REF"; echo "head=$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
    echo "failing=$(field "$RB_LINE" failing)"; } > "$PENDING"
  echo "BASE: $BASE ($BASE_NOTE)"
  echo "RECHECK_OF: $RB_SNAP"
  echo "OPEN_FINDINGS: $OPENF ($OPENB blockers)"
  echo "STATUS: NOTHING_CHANGED"
  exit 0
fi

if [ "$NFILES" -eq 0 ] && [ "$DEPS_ONLY" = 0 ]; then
  echo "BASE: $BASE ($BASE_NOTE)"
  echo "OPEN_FINDINGS: $OPENF ($OPENB blockers)"
  echo "RULES: $NRULES"
  [ "$MODE" = scope ] && echo "RECHECK_READY: $RECHECK_READY" && echo "FIRST_AUDIT: $FIRST_AUDIT"
  echo "STATUS: NOTHING_TO_AUDIT"
  exit 0
fi

if   [ "$MODE" = full ];    then SIZE="FULL"
elif [ "$DEPS_ONLY" = 1 ];  then SIZE="NO CODE"
elif [ "$TOTAL" -lt 150 ];  then SIZE="SMALL"
elif [ "$TOTAL" -lt 1000 ]; then SIZE="MEDIUM"
else SIZE="LARGE"; fi

if [ "$MODE" = scope ]; then
  # light: every changed file is styling or plain text (no code), so the free
  # quick check is enough for now; the next step audit still reviews them.
  # Markdown that steers an AI agent (CLAUDE.md, AGENTS.md, skills and agents
  # under .claude/, Copilot or Cursor rules) counts as code: it's how the project behaves.
  KIND=code
  awk -F'\t' '{ print $NF }' "$TMP/changed" > "$TMP/paths"
  if [ "$NFILES" -gt 0 ] && ! grep -viqE '\.(css|scss|sass|less|md|rst)$' "$TMP/paths" \
      && ! grep -iqE '(^|/)(CLAUDE(\.local)?|AGENTS|SKILL|GEMINI)\.md$|copilot-instructions\.md$|(^|/)\.(claude|cursor|github)/' "$TMP/paths"; then
    KIND=light
  fi
  echo "BASE: $BASE ($BASE_NOTE)"
  echo "SIZE: $SIZE ($TOTAL lines, $NFILES files)"
  echo "CHANGE_KIND: $KIND"
  echo "OPEN_FINDINGS: $OPENF ($OPENB blockers)"
  echo "RULES: $NRULES"
  echo "RECHECK_READY: $RECHECK_READY"
  echo "FIRST_AUDIT: $FIRST_AUDIT"
  exit 0
fi

echo "== AUDIT SCOPE =="
echo "MODE: $MODE"
echo "BASE: $BASE ($BASE_NOTE)"
echo "SNAPSHOT: $SNAP"
[ "$MODE" = recheck ] && echo "RECHECK_OF: $RB_SNAP"
echo "SIZE: $SIZE ($TOTAL lines, $NFILES files)"
echo "DIFF: $DIFF_SHOWN $BASE $SNAP -- <file>"
if [ "$MODE" = full ]; then
  echo "AREAS (folder: lines / files):"
  awk -F'\t' '{
      n = split($3, p, "/")
      d = (n > 2) ? p[1] "/" p[2] : ((n == 2) ? p[1] : ".")
      L[d] += ($1 == "-") ? 0 : $1; F[d]++
    } END { for (d in L) printf "%d\t  %s: %d / %d\n", L[d], d, L[d], F[d] }' "$TMP/numstat" \
    | sort -rn | cut -f2- > "$TMP/areas"
  head -n 60 "$TMP/areas"
  N="$(wc -l < "$TMP/areas" | tr -d ' ')"
  if [ "$N" -gt 60 ]; then
    AF="$(git rev-parse --git-path audit-areas.txt)"; cp "$TMP/areas" "$AF"
    echo "  ... +$((N - 60)) more folders - every folder must go into an area; full list: $AF"
  fi
else
  echo "FILES:"
  head -n 80 "$TMP/changed" | sed 's/^/  /'
  [ "$NFILES" -gt 80 ] && echo "  ... +$((NFILES - 80)) more (list them with the DIFF command and --name-status)"
  [ "$DEPS_ONLY" = 1 ] && echo "  (no code to review: only lockfiles, build output, media or minified files changed - see LEFT OUT)"
fi
if [ "$NOUT" -gt 0 ]; then
  echo "LEFT OUT: $NOUT changed file(s) not reviewed as build output, lockfiles, media or minified code: $(head -n 5 "$TMP/leftout" | tr '\n' ' ')$([ "$NOUT" -gt 5 ] && echo "+$((NOUT - 5)) more")"
fi

# Added lines as "file:line: text" - used by the scans below.
g diff "${DIFF[@]}" -U0 "$BASE" "$SNAP" -- . "${EXCL[@]}" | awk '
  /^diff --git / { hdr = 1; next }
  hdr && /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); sub(/\t$/, "", f); next }
  /^@@/ { hdr = 0; match($0, /\+[0-9]+/); n = substr($0, RSTART + 1, RLENGTH - 1) + 0; next }
  hdr { next }
  /^\+/ { print f ":" n ": " substr($0, 2); n++ }
' > "$TMP/added"
g diff "${DIFF[@]}" -U0 "$BASE" "$SNAP" -- . "${SCAN_EXCL[@]}" | awk '
  /^diff --git / { hdr = 1; next }
  hdr && /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); sub(/\t$/, "", f); next }
  /^@@/ { hdr = 0; match($0, /\+[0-9]+/); n = substr($0, RSTART + 1, RLENGTH - 1) + 0; next }
  hdr { next }
  /^\+/ { print f ":" n ": " substr($0, 2); n++ }
' > "$TMP/added_scan"

# ---------- free checks ----------
echo
echo "== FREE CHECKS =="
TIMEOUT="${AUDIT_TIMEOUT:-240}"   # well under the Bash tool's 10-minute limit
FAILED=""; SKIPPED=""; RAN=0

# Runs one check with no stdin (nothing can wait for input) and a time limit.
# Each check gets its own process group, so a timeout also stops what it started.
# Runs a command with no stdin and a time limit, output in $TMP/out.
# Sets rc and TIMED (1 if it was stopped). Its own process group, so a timeout
# also stops whatever it started.
timed() {
  limit="$1"; shift
  rm -f "$TMP/timedout"
  set -m
  ( CI=1 "$@" </dev/null >"$TMP/out" 2>&1 ) &
  pid=$!
  ( trap 'exit 0' TERM
    sleep "$limit" & wait $!
    touch "$TMP/timedout"
    kill -TERM -- "-$pid" 2>/dev/null; sleep 3; kill -KILL -- "-$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  set +m
  CUR_PID=$pid; CUR_WD=$wd
  wait "$pid" 2>/dev/null; rc=$?
  kill -TERM -- "-$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  # Anything the check started and left running (a server, a watcher) is stopped too.
  LEFTRUN=0
  if kill -0 -- "-$pid" 2>/dev/null; then
    LEFTRUN=1; kill -TERM -- "-$pid" 2>/dev/null; sleep 1; kill -KILL -- "-$pid" 2>/dev/null
  fi
  CUR_PID=""; CUR_WD=""
  TIMED=0; [ -f "$TMP/timedout" ] && TIMED=1
  return 0
}

run_check() {
  name="$1"; shift
  timed "$TIMEOUT" "$@"
  RAN=$((RAN + 1))
  if [ "$TIMED" = 1 ]; then
    echo "  $name: FAIL (stopped after ${TIMEOUT}s - is it waiting or watching for changes?)"
    FAILED="$FAILED $name"
  elif [ "$rc" -eq 0 ]; then
    echo "  $name: PASS$([ "$LEFTRUN" = 1 ] && echo " (it left processes running; they were stopped)")"
  else
    echo "  $name: FAIL (exit $rc)"
    grep -iE '(error|fail|✗|×|expected|assert|cannot|not found|undefined)' "$TMP/out" \
      | grep -vE '^[[:space:]]+at ' | head -n 15 > "$TMP/err"
    [ -s "$TMP/err" ] || grep -v '^[[:space:]]*$' "$TMP/out" | tail -n 20 > "$TMP/err"
    cut -c1-200 "$TMP/err" | sed 's/^/    | /'
    FAILED="$FAILED $name"
  fi
}

if [ -f package.json ] && command -v node >/dev/null 2>&1; then
  if   [ -f pnpm-lock.yaml ]; then PM="pnpm"
  elif [ -f yarn.lock ]; then PM="yarn"
  elif [ -f bun.lockb ] || [ -f bun.lock ]; then PM="bun"
  else PM="npm"; fi
  SCRIPTS="$(node -e '
    const s = (require("./package.json").scripts) || {};
    for (const k of ["typecheck","type-check","check-types","lint","test","build"]) {
      if (!s[k]) continue;
      if (k === "test" && /no test specified/.test(s[k])) continue;
      process.stdout.write(k + "\n");
    }' 2>/dev/null)"
  HAS_TC=0
  for k in $SCRIPTS; do case "$k" in typecheck|type-check|check-types) HAS_TC=1 ;; esac; done
  if [ "$HAS_TC" -eq 0 ] && [ -f tsconfig.json ] && [ -x node_modules/.bin/tsc ]; then
    run_check "typecheck" node_modules/.bin/tsc --noEmit -p .
  fi
  for k in $SCRIPTS; do
    if [ "$k" = "build" ] && [ "${AUDIT_SKIP_BUILD:-0}" = "1" ]; then
      echo "  build: SKIPPED"; SKIPPED="$SKIPPED build"; continue
    fi
    run_check "$k" "$PM" run "$k"
  done
fi
if { [ -f pyproject.toml ] || [ -f requirements.txt ]; } && command -v python3 >/dev/null 2>&1; then
  if command -v ruff >/dev/null 2>&1; then run_check "ruff" ruff check .; fi
  if python3 -c "import pytest" >/dev/null 2>&1 && { [ -d tests ] || [ -d test ]; }; then
    run_check "pytest" python3 -m pytest -q -x
  fi
fi
[ "$RAN" -eq 0 ] && [ -z "$SKIPPED" ] && echo "  (no typecheck/lint/test/build scripts found - review only)"

# Checks that were already failing at the last audit don't block this one.
BASELINE="none"; BASE_FAILING=""
case "$BASE_ENTRY" in *"failing="*) BASELINE="known"; BASE_FAILING="$(field "$BASE_ENTRY" failing | tr ',' ' ')" ;; esac
NEW=""; KNOWN=""
for n in $FAILED; do
  case " $BASE_FAILING " in *" $n "*) KNOWN="$KNOWN $n" ;; *) NEW="$NEW $n" ;; esac
done
RECORD="$FAILED"   # what the log will remember as failing; skipped checks keep their old state
for n in $SKIPPED; do case " $BASE_FAILING " in *" $n "*) RECORD="$RECORD $n" ;; esac; done

# ---------- scans ----------
echo
echo "== SCANS =="
SECRET_RE='(sk-[A-Za-z0-9_-]{20,}|sk_live_[A-Za-z0-9]{16,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|gh[pousr]_[A-Za-z0-9]{30,}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY|re_[A-Za-z0-9_]{20,}|(api[_-]?key|secret|password|passwd|token|auth[_-]?key)[A-Za-z0-9_]*["'\'']?[[:space:]]*[:=][[:space:]]*["'\''][^"'\''[:space:]]{12,}["'\''])'  # audit:allow-secret
PLACEHOLDER_RE='(example|placeholder|your[_-]|xxxx|changeme|dummy|redacted|<[a-z_-]+>)'
# Keeps a candidate line ("file:line: text") if any secret-looking match on it is
# not a placeholder. Lines with the comment "audit:allow-secret" opt out
# (test fixtures, patterns). Prints "file:line".
not_placeholder() {
  while IFS= read -r l; do
    t="${l#*: }"
    case "$t" in *audit:allow-secret*) continue ;; esac
    m="$(printf '%s\n' "$t" | grep -oEi "$SECRET_RE" | grep -viE "$PLACEHOLDER_RE" | head -n 1)"
    [ -n "$m" ] && printf '%s\t%s\n' "${l%%: *}" "$m"
  done
}
grep -aEi "$SECRET_RE" "$TMP/added_scan" | not_placeholder > "$TMP/secrets"

# Env files added or changed in this scope: always a note to fix. A value counts
# as a secret unless it's public by design (VITE_, NEXT_PUBLIC_...), empty, a
# placeholder, or plainly config (ports, hosts, modes).
ENV_RE='(^|/)(\.env(\..+)?|\.dev\.vars)$'
awk -F'\t' '$1 != "D" { print $NF }' "$TMP/changed" | grep -E "$ENV_RE" \
  | grep -vE '\.(example|sample|template)$' > "$TMP/envs"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  g show "$SNAP:$f" 2>/dev/null | awk -v f="$f" '{ print f ":" NR ": " $0 }' > "$TMP/envlines"
  grep -Ei "$SECRET_RE" "$TMP/envlines" | not_placeholder >> "$TMP/secrets"
  awk -v ph="$PLACEHOLDER_RE" -v q="'" '{
    t = $0; sub(/^[^:]*:[0-9]+: /, "", t); loc = $0; sub(/: .*$/, "", loc)
    if (t ~ /audit:allow-secret/) next
    sub(/^[ \t]*export[ \t]+/, "", t); sub(/^[ \t]+/, "", t)
    if (t ~ /^#/ || index(t, "=") == 0) next
    key = substr(t, 1, index(t, "=") - 1); val = substr(t, index(t, "=") + 1)
    sub(/[ \t]+$/, "", key); sub(/^[ \t]+/, "", val); sub(/[ \t]+#.*$/, "", val); sub(/[ \t]+$/, "", val)
    gsub("^[\"" q "]|[\"" q "]$", "", val)
    K = toupper(key)
    if (val == "" || tolower(val) ~ ph || val ~ /^pk_/) next
    if (K ~ /^(VITE_|NEXT_PUBLIC_|PUBLIC_|REACT_APP_|EXPO_PUBLIC_|NUXT_PUBLIC_|GATSBY_)/) next
    if (K ~ /(^|_)(ANON|PUBLISHABLE)_KEY$/) next                       # public by design
    if (val ~ /:\/\/[^\/:@]*:[^@\/]+@/) { print loc "\t" val; next }          # credentials in a URL
    if (K ~ /(^|_)(URL|URI|HOST|PORT|ENDPOINT|DOMAIN|REGION|ID|NAME|ENV|MODE|LEVEL|PREFIX|PROVIDER|REALM|SHA|VERSION)$/) next
    if (K ~ /SECRET|PRIVATE_KEY/ || K ~ /(^|_)(KEY|TOKEN|PASSWORD|PASSWD|PASS|PWD|CREDENTIAL|CREDENTIALS|DSN|SALT)$/) { print loc "\t" val; next }
    if (val ~ /^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) print loc "\t" val                # a JWT under any other name
  }' "$TMP/envlines" >> "$TMP/secrets"
done < "$TMP/envs"

# Each one as "file:line fp:<7 characters>": a fingerprint of the value, so a
# secret the owner accepted is recognised even after its line moves.
: > "$TMP/secrets.fp"
sort -u "$TMP/secrets" | while IFS="$(printf '\t')" read -r loc val; do
  [ -n "$loc" ] || continue
  printf '%s fp:%s\n' "$loc" "$(printf '%s' "$val" | git hash-object --stdin | cut -c1-7)"
done | awk '!seen[$1]++' > "$TMP/secrets.fp"
# Accepted earlier: same file and fingerprint, or (older records) the same place.
: > "$TMP/acc"
[ -f .claude/audit-findings.md ] && grep -aE '^- \[~\] [0-9a-f]{5} [|] [A-Z]+ [|] secret [|] ' .claude/audit-findings.md \
  | awk -F ' [|] ' '{ w = $4; f = w; sub(/:[0-9]+$/, "", f); fp = ""
      if (match($5, /fp:[0-9a-f]+/)) fp = substr($5, RSTART, RLENGTH)
      if (fp != "") print "F " f " " fp; else print "W " w }' > "$TMP/acc"
: > "$TMP/secrets.acc"
awk -v acc="$TMP/secrets.acc" 'FILENAME == ARGV[1] { a[$0] = 1; next }
  { f = $1; sub(/:[0-9]+$/, "", f); if (("W " $1) in a || ("F " f " " $2) in a) print > acc; else print }' \
  "$TMP/acc" "$TMP/secrets.fp" > "$TMP/secrets"
NSECRETS="$(wc -l < "$TMP/secrets" | tr -d ' ')"
NSACC="$(wc -l < "$TMP/secrets.acc" | tr -d ' ')"
if [ "$NSECRETS" -gt 0 ]; then
  echo "  secrets: $NSECRETS POSSIBLE (values hidden) at:"; head -n 15 "$TMP/secrets" | sed 's/^/    /'
else
  echo "  secrets: none found"
fi
[ "$NSACC" -gt 0 ] && echo "  secrets accepted earlier (not counted): $(cut -d' ' -f1 "$TMP/secrets.acc" | head -n 5 | tr '\n' ' ')"
NENV="$(wc -l < "$TMP/envs" | tr -d ' ')"
if [ "$NENV" -gt 0 ]; then
  echo "  env files that will be committed (not gitignored):"; sed 's/^/    /' "$TMP/envs"
else
  echo "  env files: ok"
fi

grep -E '(console\.(log|debug)\(|debugger;?$|debugger;|(TODO|FIXME|HACK)[:( ]|\.only\(|print\(.DEBUG)' "$TMP/added" \
  | while IFS= read -r l; do
      if printf '%s\n' "${l#*: }" | grep -qEi "$SECRET_RE"; then printf '%s: (line not shown - it may hold a secret)\n' "${l%%: *}"
      else printf '%s\n' "$l" | cut -c1-140; fi
    done > "$TMP/leftovers"
NLEFT="$(wc -l < "$TMP/leftovers" | tr -d ' ')"
if [ "$NLEFT" -gt 0 ]; then
  echo "  leftovers (debug/TODO): $NLEFT"; head -n 15 "$TMP/leftovers" | sed 's/^/    /'
else
  echo "  leftovers: none"
fi

{ awk -F'\t' '{ print $NF }' "$TMP/changed"; cat "$TMP/locks"; } > "$TMP/allfiles"
NTEST="$(grep -cE '(\.test\.|\.spec\.|__tests__/|(^|/)tests?/)' "$TMP/allfiles")"
NSRC="$(grep -cE '\.(ts|tsx|js|jsx|mjs|cjs|py|go|rs|vue|svelte|sh)$' "$TMP/allfiles")"
echo "  tests touched: $NTEST test files / $NSRC code files changed"

# ---------- stack checks ----------
# Only where they apply, and only when the related files changed (or in a full
# audit, or with AUDIT_DEPS=1 for deep audits). They never stop the audit.
changed_re() { grep -qE "$1" "$TMP/allfiles"; }
WIDE=0; { [ "$MODE" = full ] || [ "${AUDIT_DEPS:-0}" = 1 ]; } && WIDE=1

# Vulnerable packages (production dependencies only).
DEPS="-"
if [ -f package.json ] && command -v node >/dev/null 2>&1 \
   && { [ "$WIDE" = 1 ] || changed_re '(^|/)(package\.json|package-lock\.json|pnpm-lock\.yaml)$'; }; then
  if [ -f package-lock.json ] && command -v npm >/dev/null 2>&1; then AUD="npm"; set -- npm audit --omit=dev --json
  elif [ -f pnpm-lock.yaml ] && command -v pnpm >/dev/null 2>&1; then AUD="pnpm"; set -- pnpm audit --prod --json
  else AUD=""; fi
  if [ -z "$AUD" ]; then
    DEPS="skipped (needs package-lock.json with npm, or pnpm-lock.yaml with pnpm)"
  else
    timed 90 "$@"
    if [ "$TIMED" = 1 ]; then DEPS="skipped ($AUD audit took too long)"
    else
      DEPS="$(node -e '
        let s = ""; process.stdin.on("data", d => s += d).on("end", () => {
          let j; try { j = JSON.parse(s.slice(s.indexOf("{"))); } catch (e) { process.stdout.write("x"); return; }
          const v = j.metadata && j.metadata.vulnerabilities;
          if (!v) { process.stdout.write("x"); return; }
          const names = new Set();
          for (const [k, x] of Object.entries(j.vulnerabilities || {})) if (/^(critical|high)$/.test(x.severity)) names.add(k);
          for (const a of Object.values(j.advisories || {})) if (/^(critical|high)$/.test(a.severity)) names.add(a.module_name);
          const list = [...names].slice(0, 8).join(", ");
          process.stdout.write((v.critical || 0) + " critical, " + (v.high || 0) + " high" + (list ? " (" + list + ")" : ""));
        });' < "$TMP/out" 2>/dev/null)"
      [ -z "$DEPS" ] || [ "$DEPS" = x ] && DEPS="skipped ($AUD audit failed - offline?)"
    fi
  fi
  echo "  dependencies: $DEPS"
fi

# Supabase: which project, and whether the database schema changed.
SUPA="-"
if [ -f supabase/config.toml ] || { [ -f package.json ] && grep -q 'supabase' package.json; }; then
  REFID="$(g grep -hoE 'https://[a-z0-9]{20}\.supabase\.co' "$SNAP" -- . ':(exclude,glob)**/node_modules/**' 2>/dev/null \
    | sed 's|https://||; s|\.supabase\.co||' | sort | uniq -c | sort -rn | awk 'NR == 1 { print $2 }')"
  SCHEMA=no; changed_re '(^|/)supabase/migrations/|\.sql$' && SCHEMA=yes
  # Usually the URL lives in a gitignored env file: read just the project id from there.
  if [ -z "$REFID" ]; then
    REFID="$(cat .env .env.* .dev.vars */.env */.env.* 2>/dev/null | grep -oE 'https://[a-z0-9]{20}\.supabase\.co' \
      | sed 's|https://||; s|\.supabase\.co||' | sort | uniq -c | sort -rn | awk 'NR == 1 { print $2 }')"
  fi
  SUPA="project ${REFID:-unknown}, schema changed: $SCHEMA"
  echo "  supabase: $SUPA"
fi

# Cloudflare: wrangler config sanity.
CF="-"
WCFG="$(g ls-tree -r --name-only "$SNAP" | grep -E '(^|/)wrangler\.(toml|jsonc?)$' | grep -v 'node_modules/' | head -n 5)"
if [ -n "$WCFG" ] && { [ "$WIDE" = 1 ] || changed_re '(^|/)wrangler\.(toml|jsonc?)$'; }; then
  CUTOFF="$(( $(date +%Y) - 1 ))-$(date +%m-%d)"
  CF=""
  for w in $WCFG; do
    d="$(g show "$SNAP:$w" | sed -n 's/.*compatibility_date[" ]*[=:][[:space:]]*"\([0-9-]*\)".*/\1/p' | head -n 1)"
    if [ -z "$d" ]; then CF="$CF $w: no compatibility_date;"
    elif [ "$d" \< "$CUTOFF" ]; then CF="$CF $w: compatibility_date $d is over a year old;"
    fi
  done
  CF="${CF# }"; CF="${CF%;}"; [ -n "$CF" ] || CF="ok"
  echo "  cloudflare: $CF"
fi

# ---------- result ----------
words() { set -- $1; [ $# -gt 0 ] && echo "$*" || echo "-"; }
csv() { set -- $1; IFS=,; echo "$*"; }
{ echo "snap=$SNAP"
  echo "ref=$REF"
  echo "head=$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
  echo "failing=$(csv "$RECORD")"
} > "$PENDING"

echo
echo "== RESULT =="
echo "CHECKS_FAILED: $(words "$NEW")"
echo "KNOWN_FAILING: $(words "$KNOWN")"
echo "BASELINE: $BASELINE"
echo "SECRETS_FLAGGED: $NSECRETS"
echo "ENV_FILES: $NENV"
echo "LEFTOVERS: $NLEFT"
echo "OPEN_FINDINGS: $OPENF ($OPENB blockers)"
echo "RULES: $NRULES"
echo "DEPENDENCIES: $DEPS"
echo "SUPABASE: $SUPA"
echo "CLOUDFLARE: $CF"
if [ -n "$(echo $NEW)" ]; then echo "STATUS: CHECKS_FAILED"
elif [ "$DEPS_ONLY" = 1 ]; then echo "STATUS: DEPS_ONLY"
else echo "STATUS: READY_FOR_REVIEW"; fi
