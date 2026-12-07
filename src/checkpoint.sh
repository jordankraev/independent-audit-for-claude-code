#!/usr/bin/env bash
# audit/checkpoint.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Logs the result in .claude/audit-log.md. PASS, NOTES and ACCEPT also make the
# audited snapshot the new starting point; FAIL and QUICK leave it where it was.
# It never commits or stages anything, and edits only its own files in .claude/
# (the log, and .gitattributes so the audit files merge cleanly).
#
# Usage: checkpoint.sh <PASS|NOTES|FAIL|STOPPED|QUICK|PARTIAL|UI|ACCEPT> "short summary"
#        checkpoint.sh SAVE   commit just the audit files (log, findings, rules,
#                             .gitattributes) and nothing else, for sessions whose
#                             copy of the project is thrown away (browser, phone)
#   UI: a UI check (/audit ui); like ACCEPT it takes a fresh snapshot, but it
#   never moves the checkpoint.
#   STOPPED: the audit stopped before any review (a check broke).
#   PARTIAL: a review that didn't cover everything (a recheck that found new
#   work, or files an auditor couldn't get to).
#   FAIL, STOPPED, QUICK and PARTIAL leave the checkpoint where it was.
#   PASS/NOTES/FAIL/QUICK use the snapshot collect.sh took at the start of the
#   audit, so edits made while the audit ran stay unaudited.
#   ACCEPT takes a fresh snapshot (no collect.sh needed).
set -u

VERDICT="${1:-}"; SUMMARY="${2:-}"
if [ "$VERDICT" = SAVE ]; then
  ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
  cd "$ROOT" || exit 2
  set --
  for f in .claude/audit-log.md .claude/audit-findings.md .claude/audit-rules.md .claude/.gitattributes; do
    [ -f "$f" ] || continue
    if git check-ignore -q "$f" 2>/dev/null; then echo "Not saved (gitignored): $f"; continue; fi
    set -- "$@" "$f"
  done
  [ $# -gt 0 ] || { echo "No audit files to save."; exit 0; }
  busy=""
  for x in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do [ -f "$(git rev-parse --git-path "$x")" ] && busy=1; done
  for x in rebase-merge rebase-apply sequencer; do [ -d "$(git rev-parse --git-path "$x")" ] && busy=1; done
  if [ -n "$busy" ]; then
    echo "A merge, rebase, cherry-pick or revert is in progress, so the audit files weren't committed. They'll go with the next commit."; exit 0
  fi
  git add -- "$@" 2>/dev/null
  if git diff --cached --quiet -- "$@" 2>/dev/null && git rev-parse -q --verify HEAD >/dev/null; then
    echo "Audit files already committed."; exit 0
  fi
  if git commit -q -m "audit: record results (/audit)" --only -- "$@"; then
    echo "Committed the audit files (nothing else): $*"
  else
    echo "Couldn't commit the audit files; they'll go with the next commit."; exit 1
  fi
  exit 0
fi
case "$VERDICT" in PASS|NOTES|FAIL|STOPPED|QUICK|PARTIAL|UI|ACCEPT) ;; *)
  echo "usage: checkpoint.sh <PASS|NOTES|FAIL|STOPPED|QUICK|PARTIAL|UI|ACCEPT> \"summary\""; exit 1 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"   # before cd, so a relative path still works
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2

BR="$(git symbolic-ref -q --short HEAD 2>/dev/null || true)"
if [ -n "$BR" ]; then REF="refs/worktree/audit/branch/$(printf '%s' "$BR" | sed 's/%/%25/g; s|/|%2F|g')"
else REF="refs/worktree/audit/detached"; fi
LOG=".claude/audit-log.md"
PENDING="$(git rev-parse --git-path audit-pending)"
field() { printf '%s\n' "$1" | sed -n "s/.*<!-- audit .*$2=\([^ ]*\).*-->.*/\1/p"; }

if [ "$VERDICT" = ACCEPT ] || [ "$VERDICT" = UI ]; then
  SNAP="$(bash "$HERE/collect.sh" --snapshot)" || { echo "Could not take a snapshot."; exit 1; }
  HEADC="$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
  # Nothing was checked, so keep the last known list of failing checks.
  LAST=""
  [ -f "$LOG" ] && LAST="$(grep -E ' · (PASS|NOTES|ACCEPT) · .*<!-- audit ' "$LOG" | tail -n 1)"
  case "$LAST" in *"failing="*) FAILING=" failing=$(field "$LAST" failing)" ;; *) FAILING="" ;; esac
else
  [ -f "$PENDING" ] || { echo "No audit in progress here - run collect.sh first."; exit 1; }
  SNAP="$(sed -n 's/^snap=//p' "$PENDING")"
  P_REF="$(sed -n 's/^ref=//p' "$PENDING")"; [ -n "$P_REF" ] && REF="$P_REF"
  HEADC="$(sed -n 's/^head=//p' "$PENDING")"
  FAILING=" failing=$(sed -n 's/^failing=//p' "$PENDING")"
fi

if [ -z "$SNAP" ] || ! git cat-file -e "$SNAP^{commit}" 2>/dev/null; then
  echo "The saved audit snapshot is missing or broken - run collect.sh again. Nothing was logged."; exit 1
fi

# Merging branches keeps both sides' audit lines instead of conflicting. Added to
# an existing .claude/.gitattributes when its lines are missing.
attrs() {
  mkdir -p .claude
  A=.claude/.gitattributes
  [ -f "$A" ] || printf '%s\n' "# Written by /audit (audit-for-claude-code): merging branches keeps both sides' audit lines." > "$A"
  [ -n "$(tail -c 1 "$A")" ] && echo >> "$A"   # never append onto a last line without a newline
  for f in audit-log.md audit-findings.md; do
    grep -qE "^$f[[:space:]].*merge=union" "$A" 2>/dev/null || printf '%s merge=union\n' "$f" >> "$A"
  done
}
attrs

SUMMARY="$(printf '%s' "$SUMMARY" | tr '\r\n' '  ' | sed 's/-->/->/g; s/<!--/<-/g')"

# A step, deep or full audit that follows rechecks or reviews which didn't cover
# everything (PARTIAL, STOPPED): the findings those left open were in this audit's
# brief, so tag them with this audit. Otherwise the next recheck (which starts from
# this audit) would list them only as older findings and never check them.
carry_findings() {
  FF=.claude/audit-findings.md
  [ -f "$LOG" ] && [ -f "$FF" ] || return 0
  case "$SUMMARY" in recheck:*) return 0 ;; esac
  TAGS=" "; SAW_RECHECK=0
  while IFS= read -r line; do
    case "$line" in *"<!-- audit "*) ;; *) continue ;; esac
    case "$line" in *" · QUICK · "*|*" · UI · "*|*" · ACCEPT · "*) continue ;; esac
    h="$(field "$line" head)"; s7="$(field "$line" snap | cut -c1-7)"
    if [ -n "$h" ] && [ "$h" != none ] && ! { git cat-file -e "$h^{commit}" 2>/dev/null && git merge-base --is-ancestor "$h" HEAD 2>/dev/null; }; then
      continue   # an audit on another line of history
    fi
    case "$line" in
      *" · PARTIAL · "*" · recheck:"*|*" · STOPPED · "*" · recheck:"*) SAW_RECHECK=1; TAGS="$TAGS$s7 " ;;
      *" · PARTIAL · "*|*" · STOPPED · "*) TAGS="$TAGS$s7 " ;;
      *) [ "$SAW_RECHECK" = 1 ] && TAGS="$TAGS$s7 "; break ;;
    esac
  done <<LOGEND
$(awk '{a[NR]=$0} END{for (i=NR; i>0; i--) print a[i]}' "$LOG")
LOGEND
  [ "$TAGS" = " " ] && return 0
  TAGS="$TAGS" NEW="$(printf '%s' "$SNAP" | cut -c1-7)" awk -F ' [|] ' '
    /^- \[ \] [0-9a-f]+ [|] / && NF >= 6 {
      n = split($6, w, " "); t = w[n]
      if (t ~ /^@[0-9a-f]+$/ && index(ENVIRON["TAGS"], " " substr(t, 2) " ")) {
        f = $6; sub(/ @[0-9a-f]+$/, "", f)
        line = $1; for (i = 2; i <= NF; i++) line = line " | " (i == 6 ? f " @" ENVIRON["NEW"] : $i)
        print line; next
      }
    }
    { print }' "$FF" > "$FF.tmp" && mv "$FF.tmp" "$FF"
}
case "$VERDICT" in PASS|NOTES|FAIL|PARTIAL) carry_findings ;; esac

mkdir -p .claude
if [ ! -f "$LOG" ]; then
  printf '# Audit log\n\nWritten by /audit. Commit it with your work: browser sessions use it to find where the last audit ended.\n\n' > "$LOG"
fi
printf -- '- %s · %s · %s · %s <!-- audit head=%s snap=%s%s -->\n' \
  "$(date '+%Y-%m-%d %H:%M')" "$VERDICT" "$(printf '%s' "$HEADC" | cut -c1-7)" "$SUMMARY" \
  "$HEADC" "$SNAP" "$FAILING" >> "$LOG"
rm -f "$PENDING"

IGN=""
for f in "$LOG" .claude/audit-findings.md .claude/audit-rules.md; do
  git check-ignore -q "$f" 2>/dev/null && IGN="$IGN $f"
done
if [ -n "$IGN" ]; then
  echo "Note: gitignored:$IGN - so browser sessions and fresh copies won't see where audits ended or what's open."
  echo "      If .gitignore has '.claude/', change it to '.claude/*' and add the line '!.claude/audit-*.md'."
fi

case "$VERDICT" in
  FAIL)  echo "Logged FAIL. Checkpoint not moved - the next /audit re-checks this whole step." ;;
  STOPPED) echo "Logged STOPPED. Checkpoint not moved - nothing was reviewed, so the next step audit covers the whole step." ;;
  PARTIAL) echo "Logged PARTIAL. Checkpoint not moved - the next step audit reviews this work again, including what wasn't covered." ;;
  UI)    echo "Logged UI check. Checkpoint not moved." ;;
  QUICK) echo "Logged quick check. Checkpoint not moved - the next step audit still reviews this code." ;;
  *)     git update-ref "$REF" "$SNAP" || { echo "Logged $VERDICT, but the checkpoint could not be saved."; exit 1; }
         echo "Logged $VERDICT. Checkpoint moved - the next /audit covers only work after this audit started." ;;
esac
