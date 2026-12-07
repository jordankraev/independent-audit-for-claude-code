#!/usr/bin/env bash
# audit/auto.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Turns automatic audits on or off for this project. "on" adds a short marked
# block to CLAUDE.md at the project root (created if missing), so Claude runs
# /audit by itself when it finishes a step of the build plan. Commit CLAUDE.md
# with your work and it applies in every session, browser sessions included.
#
# Usage:
#   auto.sh status    on or off
#   auto.sh on        add the block (does nothing if it's already there)
#   auto.sh off       remove the block, leaving the rest of CLAUDE.md as it was
# Works with macOS bash 3.2 and Linux.
set -u

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
F="CLAUDE.md"
TAG="<!-- audit:auto"
END="<!-- /audit:auto -->"

usage() { sed -n "9,12p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }

# The block's state: on (both markers on lines of their own; trailing spaces
# or a Windows line ending allowed), off (no start marker at the start of a
# line; one merely mentioned in the text doesn't count), or broken (a start
# marker with no end marker after it, so its instruction may still be active).
state() {
  [ -f "$F" ] || { echo off; return; }
  awk -v s="$TAG" -v e="$END" '
    { t = $0; sub(/[ \t\r]+$/, "", t) }
    index(t, s) == 1 { a = 1 } a && t == e { b = 1 }
    END { print (a && b) ? "on" : (a ? "broken" : "off") }' "$F"
}
broken() { echo "NOT CHANGED: CLAUDE.md has the start of the audit block but not its end (<!-- /audit:auto -->), so its instruction may still be active. Remove the block by hand, then try again."; exit 1; }
is_on() { [ "$(state)" = on ]; }

case "${1:-}" in
  status)
    case "$(state)" in on) echo "AUTO: on" ;; off) echo "AUTO: off" ;;
      *) echo "AUTO: broken (the audit block in CLAUDE.md has lost its end marker; remove it by hand)" ;; esac ;;
  on)
    [ "$(state)" = broken ] && broken
    if is_on; then echo "AUTO: already on (CLAUDE.md)"; exit 0; fi
    if [ -L "$F" ]; then echo "NOT CHANGED: CLAUDE.md is a link; add the lines yourself"; exit 1; fi
    # Remember what "on" adds besides the block (a newline at the end, a blank
    # line before it, the file itself), so "off" takes away exactly that.
    new=0; nl=0; sep=0
    if [ ! -e "$F" ]; then new=1
    elif [ -s "$F" ]; then
      if [ -n "$(tail -c 1 "$F")" ]; then printf '\n' >> "$F"; nl=1; fi
      if [ -n "$(tail -n 1 "$F" | tr -d ' \t\r')" ]; then printf '\n' >> "$F"; sep=1; fi
    fi
    {
      printf '%s\n' "$TAG new=$new nl=$nl sep=$sep (added by /audit auto; /audit auto off removes it) -->"
      printf '%s\n' "## Audits"
      printf '%s\n' "When you finish a step of the build plan (a feature or task that is done, not a small fix, a question or an experiment), run the audit skill (/audit) before starting the next step, and tell the user in one line that you are doing so. If the user says to skip it, skip it for that step."
      printf '%s\n' "$END"
    } >> "$F"
    echo "AUTO: on (added to CLAUDE.md)" ;;
  off)
    [ "$(state)" = broken ] && broken
    if ! is_on; then echo "AUTO: already off"; exit 0; fi
    if [ -L "$F" ]; then echo "NOT CHANGED: CLAUDE.md is a link; remove the lines yourself"; exit 1; fi
    tmp="$(mktemp)" || exit 2
    # Prints the file without the block (and without what "on" added around it).
    # Exits 3, writing nothing, if the block has no end marker.
    awk -v s="$TAG" -v e="$END" '
      { L[NR] = $0; t = $0; sub(/[ \t\r]+$/, "", t); T[NR] = t }
      END {
        for (i = 1; i <= NR; i++) if (index(T[i], s) == 1) { a = i; break }
        for (i = a + 1; i <= NR; i++) if (T[i] == e) { b = i; break }
        if (!a || !b) exit 3
        new = index(T[a], "new=1") > 0; nl = index(T[a], "nl=1") > 0; sep = index(T[a], "sep=1") > 0
        from = a; if (sep && a > 1 && T[a - 1] == "") from = a - 1
        n = 0
        for (i = 1; i <= NR; i++) if (i < from || i > b) O[++n] = L[i]
        last = (b == NR)
        for (i = 1; i <= n; i++) {
          if (i < n || !(nl && last)) print O[i]; else printf "%s", O[i]
        }
        if (n == 0 && new) exit 4
      }' "$F" > "$tmp"
    rc=$?
    if [ "$rc" = 3 ]; then rm -f "$tmp"; echo "NOT CHANGED: the end of the audit block in CLAUDE.md is missing; remove it yourself"; exit 1; fi
    if [ "$rc" = 4 ]; then
      rm -f "$tmp"; rm -f "$F" 2>/dev/null || : > "$F"
      echo "AUTO: off (removed CLAUDE.md, which only held the audit block)"; exit 0
    fi
    [ "$rc" = 0 ] || { rm -f "$tmp"; exit 2; }
    cat "$tmp" > "$F"; rm -f "$tmp"
    echo "AUTO: off (removed from CLAUDE.md)" ;;
  *) usage ;;
esac
