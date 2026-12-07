#!/usr/bin/env bash
# audit/undo.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Undoes one stage of fixes: puts back the files that stage changed, as they were
# when it started. Only the owner decides to run it (the skill asks first).
#
# Usage: undo.sh <start> <end>
#   start  the snapshot taken just before the stage's fixes (collect.sh --snapshot)
#   end    the snapshot the stage's check reviewed (its SNAPSHOT line)
#
# It refuses, changing nothing, if any of those files changed again after the
# check (someone kept working on them), or if the stage changed a .gitignore
# (then a file can look new to the stage while it existed all along). Files the
# stage added are never deleted: they're moved to .claude/audit-undo/<time>/.
# The audit's own files in .claude/ are never touched. It never commits or stages
# anything. Works with macOS bash 3.2 and Linux (git 2.23 or newer).
set -u

START="${1:-}"; END="${2:-}"
[ -n "$START" ] && [ -n "$END" ] || { sed -n "7,9p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
for c in "$START" "$END"; do
  git cat-file -e "$c^{commit}" 2>/dev/null || { echo "Not a snapshot in this project: $c. Nothing was changed."; exit 1; }
done
git restore -h 2>&1 | grep -q 'worktree' || { echo "This needs git 2.23 or newer (git restore). Nothing was changed."; exit 1; }

TMP="$(mktemp -d 2>/dev/null || mktemp -d -t audit-undo)"; trap 'rm -rf "$TMP"' EXIT
export GIT_PAGER=cat LC_ALL=C
# Files the stage changed (renames as delete + add), minus the audit's own files.
git -c core.quotePath=false diff --no-renames --name-only -z "$START" "$END" -- . \
  ':(exclude).claude/audit-log.md' ':(exclude).claude/audit-findings.md' \
  ':(exclude).claude/audit-rules.md' ':(exclude).claude/.gitattributes' > "$TMP/files" || { echo "Couldn't compare the snapshots. Nothing was changed."; exit 1; }
[ -s "$TMP/files" ] || { echo "That stage changed no files. Nothing to undo."; exit 0; }

# A changed .gitignore means "not in the snapshot" no longer means "added by the
# stage" (or "deleted by it"), so it can't be undone safely file by file.
ign="$(tr '\0' '\n' < "$TMP/files" | grep -E '(^|/)\.gitignore$' || true)"
if [ -n "$ign" ]; then
  echo "NOT UNDONE: this stage changed which files git ignores, so undo can't tell which files the stage added:"
  printf '%s\n' "$ign" | sed 's/^/  /'
  echo "Nothing was changed. Ask Claude to undo that stage's changes by hand, file by file."
  exit 1
fi

FILEMODE="$(git config --bool core.fileMode 2>/dev/null || echo true)"
# Each file must still be exactly as the check saw it (content, and the
# executable bit where git tracks it).
moved=""
while IFS= read -r -d '' f; do
  if git cat-file -e "$END:$f" 2>/dev/null; then
    want="$(git rev-parse "$END:$f")"
    if [ -L "$f" ]; then have="$(printf '%s' "$(readlink "./$f")" | git hash-object --stdin)"
    elif [ -f "$f" ]; then have="$(git hash-object -- "$f")"
    else have=""; fi
    if [ "$have" = "$want" ] && [ "$FILEMODE" = true ] && [ -f "$f" ] && [ ! -L "$f" ]; then
      mode="$(git ls-tree "$END" -- ":(literal)$f" | cut -d' ' -f1)"
      if [ "$mode" = 100755 ]; then [ -x "$f" ] || have=mode; else [ -x "$f" ] && have=mode; fi
    fi
    [ "$have" = "$want" ] || moved="$moved  $f
"
  elif [ -e "$f" ] || [ -L "$f" ]; then
    moved="$moved  $f
"
  fi
done < "$TMP/files"
if [ -n "$moved" ]; then
  echo "NOT UNDONE: these files changed again after the check, so undoing could lose that work:"
  printf '%s' "$moved"
  echo "Nothing was changed."
  exit 1
fi

# Put each file back as it was at the start. A file the stage added is moved
# aside, never deleted.
BK=".claude/audit-undo/$(date '+%Y%m%d-%H%M%S')"
n=0; failed=""; kept=0; aside=0
while IFS= read -r -d '' f; do
  if git cat-file -e "$START:$f" 2>/dev/null; then
    if git restore --source="$START" --worktree -- ":(literal)$f" 2>/dev/null; then n=$((n + 1)); else failed="$failed  $f
"; fi
  else
    if [ "$kept" = 0 ]; then mkdir -p "$BK" && printf '*\n' > ".claude/audit-undo/.gitignore"; kept=1; fi
    d="$BK/$(dirname -- "$f")"
    if mkdir -p -- "$d" && mv -- "$f" "$d/" 2>/dev/null; then n=$((n + 1)); aside=$((aside + 1)); else failed="$failed  $f
"; fi
  fi
done < "$TMP/files"
[ "$aside" -gt 0 ] && echo "Files the stage added were moved to $BK/ (not deleted)."
if [ -n "$failed" ]; then
  echo "PARTLY UNDONE: $n file(s) put back or moved aside, but these couldn't be, so they still hold the stage's changes:"
  printf '%s' "$failed"
  exit 1
fi
echo "UNDONE: $n file(s) put back as they were before the stage."
exit 0
