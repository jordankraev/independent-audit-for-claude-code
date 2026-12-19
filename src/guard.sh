#!/usr/bin/env bash
# audit/guard.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# The push guard: a git pre-push hook that warns when you push work that hasn't
# been audited, or while blockers are still open. It is set up per project, on
# this computer only (git hooks aren't pushed, so browser sessions don't have it).
#
# Usage:
#   guard.sh on [--strict]   install it; --strict stops the push instead of warning
#                            (push anyway with: git push --no-verify)
#   guard.sh off             remove it (the project's own hook stays as it was)
#   guard.sh status          is it on, and in which mode
#   guard.sh check           what the hook runs (reads git's pre-push input);
#                            exits 3 only when strict mode stops the push
# Works with macOS bash 3.2 and Linux.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
# Installed as a Claude Code plugin, this folder belongs to one plugin version and is
# removed when the plugin updates. The hook then runs a copy kept in the repository's
# git folder (with the scanner it uses), so an update never switches the guard off.
case "$HERE" in
  */.claude/plugins/*)
    if [ "${1:-}" = on ]; then
      G="$(git rev-parse --git-common-dir)"; case "$G" in (/*) ;; (*) G="$ROOT/$G" ;; esac
      if mkdir -p "$G/audit-guard" && cp "$HERE/guard.sh" "$HERE/collect.sh" "$G/audit-guard/"; then
        HERE="$(cd "$G/audit-guard" && pwd)"
      fi
    fi ;;
esac
MARK="audit-guard (audit-for-claude-code)"
BEGIN="# >>> $MARK"; END="# <<< $MARK"
LOG=".claude/audit-log.md"
ZERO="0000000000000000000000000000000000000000"

usage() { sed -n "8,14p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }

hooks_dir() {
  HP="$(git config --get core.hooksPath 2>/dev/null || true)"
  if [ -n "$HP" ]; then echo ""; return; fi
  d="$(git rev-parse --git-path hooks)"
  case "$d" in /*) echo "$d" ;; *) echo "$ROOT/$d" ;; esac
}

# The block added to the pre-push hook. It reads git's input, runs the check,
# then hands the same input to the rest of the hook. Only exit code 3 (strict
# mode) stops the push: if the guard itself fails, the push goes ahead.
block() {
  cat <<EOF
$BEGIN - turn off with: bash "$HERE/guard.sh" off
AUDIT_GUARD_IN="\$(cat)"; AUDIT_GUARD_RC=0
if [ -n "\$AUDIT_GUARD_IN" ] && [ -f "$HERE/guard.sh" ]; then
  printf '%s\n' "\$AUDIT_GUARD_IN" | bash "$HERE/guard.sh" check || AUDIT_GUARD_RC=\$?
fi
if [ "\$AUDIT_GUARD_RC" -eq 3 ]; then exit 1; fi
if [ -n "\$AUDIT_GUARD_IN" ]; then
exec 0<<AUDIT_GUARD_EOF
\$AUDIT_GUARD_IN
AUDIT_GUARD_EOF
else
exec 0</dev/null
fi
$END
EOF
}

strip_block() {   # print the hook without our block
  B="$BEGIN" E="$END" awk 'index($0, ENVIRON["B"]) == 1 { skip = 1 } !skip { print } index($0, ENVIRON["E"]) == 1 { skip = 0 }' "$1"
}

on() {
  mode=warn; [ "${1:-}" = "--strict" ] && mode=strict
  D="$(hooks_dir)"
  if [ -z "$D" ]; then
    echo "This project manages its git hooks itself (core.hooksPath = $(git config --get core.hooksPath))."
    echo "Add this line near the top of its pre-push hook to turn the guard on:"
    echo "  AUDIT_GUARD_IN=\"\$(cat)\"; AUDIT_GUARD_RC=0; printf '%s\\n' \"\$AUDIT_GUARD_IN\" | bash \"$HERE/guard.sh\" check || AUDIT_GUARD_RC=\$?; if [ \$AUDIT_GUARD_RC -eq 3 ]; then exit 1; fi"
    echo "  (if the hook reads git's input after that line, have it use \$AUDIT_GUARD_IN instead)"
    git config audit.guard "$mode"
    exit 1
  fi
  mkdir -p "$D"
  H="$D/pre-push"
  if [ -L "$H" ]; then
    echo "This project's pre-push hook is a link to a shared file, so the guard won't change it."
    echo "To turn the guard on, add this line near the top of that hook:"
    echo "  AUDIT_GUARD_IN=\"\$(cat)\"; AUDIT_GUARD_RC=0; printf '%s\\n' \"\$AUDIT_GUARD_IN\" | bash \"$HERE/guard.sh\" check || AUDIT_GUARD_RC=\$?; if [ \$AUDIT_GUARD_RC -eq 3 ]; then exit 1; fi"
    git config audit.guard "$mode"
    exit 1
  fi
  if [ -f "$H" ] && [ ! -x "$H" ]; then
    echo "This project's pre-push hook is switched off (not executable), so git doesn't run it."
    echo "Adding the guard would switch it back on, so nothing was changed. To turn the guard on,"
    echo "either delete or rename that hook ($H), or make it executable yourself, then run this again."
    exit 1
  fi
  if [ -f "$H" ]; then
    # The interpreter: the program after #!, or after env and its options.
    prog="$(head -n 1 "$H" | sed 's/^#!//' | awk '{ n = split($1, a, "/"); p = a[n]
      if (p == "env") for (i = 2; i <= NF; i++) if (substr($i, 1, 1) != "-") { n = split($i, a, "/"); p = a[n]; break }
      print p }')"
    case "$prog" in
      sh|bash|dash|zsh|ksh) ;;
      *) echo "The existing pre-push hook isn't a sh/bash script, so the guard can't be added to it safely."
         echo "Add this near its start instead: bash \"$HERE/guard.sh\" check (stop the push if it exits 3)."
         exit 1 ;;
    esac
    strip_block "$H" > "$H.tmp"
    { head -n 1 "$H.tmp"; block; tail -n +2 "$H.tmp"; } > "$H.new"
    rm -f "$H.tmp"
    echo "Added the guard to the start of the existing pre-push hook; the rest of it still runs."
  else
    { echo "#!/bin/sh"; block; echo "exit 0"; } > "$H.new"
  fi
  cat "$H.new" > "$H" && rm -f "$H.new"   # keeps the file's own permissions
  chmod +x "$H"
  git config audit.guard "$mode"
  if [ "$mode" = strict ]; then
    echo "Push guard on (strict): pushes with unaudited work or open blockers are stopped. Push anyway with: git push --no-verify"
  else
    echo "Push guard on: pushes with unaudited work or open blockers show a warning."
  fi
}

off() {
  D="$(hooks_dir)"
  git config --unset audit.guard 2>/dev/null || true
  G="$(git rev-parse --git-common-dir)"; case "$G" in (/*) ;; (*) G="$ROOT/$G" ;; esac
  rm -rf "$G/audit-guard"   # the copy a plugin install keeps (see above)
  if [ -z "$D" ]; then echo "Guard setting removed. Also remove the guard line from this project's own pre-push hook."; return 0; fi
  H="$D/pre-push"
  if [ -f "$H" ] && grep -qF "$BEGIN" "$H"; then
    strip_block "$H" > "$H.tmp"
    if [ -z "$(grep -vE '^(#!.*|exit 0|[[:space:]]*)$' "$H.tmp")" ]; then rm -f "$H" "$H.tmp"
    else cat "$H.tmp" > "$H"; rm -f "$H.tmp"; fi
    echo "Push guard off."
  else
    echo "The push guard wasn't on."
  fi
}

status() {
  D="$(hooks_dir)"; mode="$(git config --get audit.guard 2>/dev/null || true)"
  if [ -n "$D" ] && [ -L "$D/pre-push" ] && { [ -n "$mode" ] || grep -qF "guard.sh\" check" "$D/pre-push" 2>/dev/null; }; then
    if grep -qF "guard.sh\" check" "$D/pre-push" 2>/dev/null; then echo "Push guard: on (${mode:-warn}), from the shared hook"
    else echo "Push guard: set to $mode, but the line isn't in the shared hook yet"; fi
  elif [ -n "$D" ] && [ -f "$D/pre-push" ] && grep -qF "$BEGIN" "$D/pre-push"; then
    echo "Push guard: on (${mode:-warn})"
  elif [ -z "$D" ] && [ -n "$mode" ]; then
    echo "Push guard: set to $mode, run from this project's own hooks (core.hooksPath)"
  else
    echo "Push guard: off"
  fi
}

# ---------- what counts as audited ----------
TMP="$(mktemp -d 2>/dev/null || mktemp -d -t audit-guard)"
trap 'rm -rf "$TMP"' EXIT
field() { printf '%s\n' "$1" | sed -n "s/.*<!-- audit .*$2=\([^ ]*\).*-->.*/\1/p"; }
have() { [ -n "$1" ] && [ "$1" != none ] && git cat-file -e "$1^{commit}" 2>/dev/null; }

# Open findings, with duplicate lines after a merge folded (fixed or accepted wins).
open_blockers() {
  awk -F ' [|] ' '/^- \[[ x~]\] [0-9a-f]+ [|] / { id = substr($1, 7)
      if (substr($0, 4, 1) != " ") decided[id] = 1; else if ($2 == "BLOCKER") open[id] = 1 }
    END { n = 0; for (id in open) if (!(id in decided)) n++; print n }'
}

# Trees whose file versions count as audited for commit $1: snapshots of passed
# audits on this computer, and for audits whose snapshot isn't here, the commit
# that recorded the audit in the log. Printed one per line, newest audits last.
audited_trees() {
  c="$1"
  { [ -f "$LOG" ] && grep -E ' · (PASS|NOTES|ACCEPT) · .*<!-- audit ' "$LOG"
    git show "$c:$LOG" 2>/dev/null | grep -E ' · (PASS|NOTES|ACCEPT) · .*<!-- audit '
  } | awk '!seen[$0]++' | tail -n 20 > "$TMP/lines"
  # Which commit added each log line (one pass over the log's history).
  git -c color.ui=never log --no-ext-diff --no-textconv --format='@@C %H' -p "$c" -- "$LOG" 2>/dev/null \
    | awk '/^@@C / { h = $2; next } /^\+- .*<!-- audit .*snap=/ { m = $0; sub(/.*snap=/, "", m); sub(/[ ].*/, "", m); print m, h }' > "$TMP/added"
  while IFS= read -r l; do
    s="$(field "$l" snap)"
    # Only the snapshot an audit reviewed counts. The commit it was taken on
    # (head=, the snapshot's parent) can hold versions that were changed before
    # the review, so it never counts.
    if have "$s"; then
      echo "$s"
    else
      # Not on this computer (e.g. audited in a browser session): trust the commit
      # that recorded the audit. Work committed together with the log line counts
      # as audited too - the one approximation the guard makes.
      b="$(awk -v s="$s" '$1 == s { print $2; exit }' "$TMP/added")"
      have "$b" && echo "$b"
    fi
  done < "$TMP/lines"
  git for-each-ref --format='%(objectname)' refs/worktree/audit/ 2>/dev/null | while IFS= read -r s; do
    have "$s" && echo "$s"
  done
}

# Prints the files in commit $1 whose content no passed audit has seen, looking
# only at files changed by commits that aren't on a remote yet. Prints "@none"
# when there's no passed audit to compare with.
unaudited() {
  c="$1"
  EX=(); while IFS= read -r x; do [ -n "$x" ] && EX+=("$x"); done <<EOF
$(bash "$HERE/collect.sh" --excludes 2>/dev/null)
EOF
  [ ${#EX[@]} -gt 0 ] || EX=(":(exclude).claude/audit-log.md")
  # Every file the push could bring that audits cover; none means nothing to say.
  git -c core.quotePath=false log --cc --format= --name-only "$c" --not --remotes -- . "${EX[@]}" 2>/dev/null \
    | awk 'NF && !seen[$0]++' > "$TMP/allcands"
  [ -s "$TMP/allcands" ] || return 0
  audited_trees "$c" | awk '!seen[$0]++' > "$TMP/trees"
  [ -s "$TMP/trees" ] || { echo "@none"; return 0; }
  # Audited versions, kept only for files this push touches.
  while IFS= read -r t; do
    git -c core.quotePath=false ls-tree -r "$t"
  done < "$TMP/trees" | awk -F '\t' 'FILENAME == ARGV[1] { want[$0] = 1; next } ($2 in want) { split($1, a, " "); print a[3] "\t" $2 }' "$TMP/allcands" - \
    | awk '!seen[$0]++' > "$TMP/seen"
  rm -rf "$TMP/memo" "$TMP/mt"; mkdir -p "$TMP/memo" "$TMP/mt"
  check_commit "$c" 0
  cat "$TMP/memo/$c"
}

# Writes the unaudited files of commit $1 to $TMP/memo/$1. A merge's result
# counts as audited where both sides were fully audited and git's own merge of
# them gives exactly the same file - so renames merge cleanly, while resolved
# conflicts and edits made during the merge are still flagged.
check_commit() {
  local c="$1" depth="$2" m p1 p2 out tree rc
  [ -f "$TMP/memo/$c" ] && return 0
  out="$TMP/memo/$c"
  # --cc: a merge lists only the files it didn't take as-is from a parent.
  git -c core.quotePath=false log --cc --format= --name-only "$c" --not --remotes -- . "${EX[@]}" 2>/dev/null \
    | awk 'NF && !seen[$0]++' > "$out.cands"
  if [ ! -s "$out.cands" ]; then : > "$out"; return 0; fi
  git -c core.quotePath=false ls-tree -r "$c" \
    | awk -F '\t' 'FILENAME == ARGV[1] { want[$0] = 1; next } ($2 in want) { split($1, a, " "); print a[3] "\t" $2 }' "$out.cands" - > "$out.mine"
  awk -F '\t' 'FILENAME == ARGV[1] { seen[$0] = 1; next } !($0 in seen)' "$TMP/seen" "$out.mine" > "$out.new"
  : > "$out.ok"
  if [ -s "$out.new" ] && [ "$depth" -lt 4 ]; then
    for m in $(git rev-list --merges "$c" --not --remotes 2>/dev/null | head -n 20); do
      set -- $(git rev-list --parents -n 1 "$m"); [ $# -eq 3 ] || continue
      p1="$2"; p2="$3"
      check_commit "$p1" $((depth + 1)); check_commit "$p2" $((depth + 1))
      [ -s "$TMP/memo/$p1" ] || [ -s "$TMP/memo/$p2" ] && continue      # a side has unaudited work
      # git's own merge (git 2.38+), worked out once per merge. On a conflict the
      # conflicted files differ from the commit's and stay flagged; with an older
      # git nothing is trusted.
      if [ ! -f "$TMP/mt/$m" ]; then
        : > "$TMP/mt/$m"
        git merge-tree --write-tree "$p1" "$p2" > "$TMP/mt/$m.raw" 2>/dev/null; rc=$?
        tree="$(head -n 1 "$TMP/mt/$m.raw")"
        if [ "$rc" -le 1 ] && [ -n "$tree" ] && ! printf '%s' "$tree" | grep -q '[^0-9a-f]'; then
          git -c core.quotePath=false ls-tree -r "$tree" \
            | awk -F '\t' 'FILENAME == ARGV[1] { want[$0] = 1; next } ($2 in want) { split($1, a, " "); print a[3] "\t" $2 }' "$TMP/allcands" - > "$TMP/mt/$m"
        fi
      fi
      cat "$TMP/mt/$m" >> "$out.ok"
    done
  fi
  awk -F '\t' 'FILENAME == ARGV[1] { ok[$0] = 1; next } !($0 in ok) { print $2 }' "$out.ok" "$out.new" > "$out"
}

check() {
  mode="$(git config --get audit.guard 2>/dev/null || echo warn)"
  msgs=""; seen_list=" "; blockers=0
  HEADC="$(git rev-parse -q --verify HEAD 2>/dev/null || true)"
  while read -r lref lsha rref rsha; do
    [ -n "${lsha:-}" ] && [ "$lsha" != "$ZERO" ] || continue                 # a delete
    [ "$(git cat-file -t "$lsha" 2>/dev/null)" = commit ] || continue         # tags etc.
    case "$seen_list" in *" $lsha "*) continue ;; esac; seen_list="$seen_list$lsha "
    name="${lref#refs/heads/}"; [ "$name" = HEAD ] && name="${rref#refs/heads/}"
    u="$(unaudited "$lsha")"
    if [ "$u" = "@none" ]; then
      msgs="${msgs}$name: no passed audit recorded yet
"
    elif [ -n "$u" ]; then
      n="$(printf '%s\n' "$u" | wc -l | tr -d ' ')"
      ex="$(printf '%s\n' "$u" | head -n 3 | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
      [ "$n" -gt 3 ] && ex="$ex, +$((n - 3)) more"
      msgs="${msgs}$name: $n file(s) not audited yet ($ex)
"
    fi
    # Open blockers as recorded for that commit (the working copy's list for the
    # checked-out commit, which is the newest).
    if [ "$lsha" = "$HEADC" ] && [ -f .claude/audit-findings.md ]; then b="$(open_blockers < .claude/audit-findings.md)"
    else b="$(git show "$lsha:.claude/audit-findings.md" 2>/dev/null | open_blockers)"; fi
    [ "${b:-0}" -gt "$blockers" ] && blockers="$b"
  done
  [ "$seen_list" = " " ] && exit 0      # nothing pushed but deletes or tags
  [ "$blockers" -gt 0 ] && msgs="${msgs}$blockers open blocker(s) in .claude/audit-findings.md
"
  [ -n "$msgs" ] || exit 0
  {
    echo "/audit push guard:"
    printf '%s' "$msgs" | sed 's/^/  - /'
    echo "  Run /audit in Claude Code before pushing."
  } >&2
  if [ "$mode" = strict ]; then
    echo "  Push stopped (strict mode). Push anyway with: git push --no-verify" >&2
    exit 3
  fi
  exit 0
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  on) on "$@" ;;
  off) off ;;
  status) status ;;
  check) check ;;
  *) usage ;;
esac
