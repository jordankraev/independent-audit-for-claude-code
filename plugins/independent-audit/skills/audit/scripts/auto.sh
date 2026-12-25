#!/usr/bin/env bash
# audit/auto.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Turns automatic audits on or off for this project, in two layers:
#  1. a short marked block in CLAUDE.md at the project root (created if missing),
#     so Claude runs /audit by itself when it finishes a step of the build plan.
#     It works everywhere CLAUDE.md is read, project threads included.
#  2. a Stop hook (.claude/hooks/audit-stop.sh, registered in .claude/settings.json)
#     that reminds Claude when it is about to stop with unaudited work, so the
#     audit isn't forgotten in a long session. Hooks run in Claude Code on your
#     computer, in Remote Control and in single-repository web sessions; project
#     threads don't run repository hooks, so there layer 1 does the job alone.
# Commit CLAUDE.md and .claude/ with your work so every session has them.
#
# Usage:
#   auto.sh status    on or off
#   auto.sh on        add both (does nothing for a part that's already there)
#   auto.sh off       remove both, leaving the rest of CLAUDE.md and settings as they were
# Works with macOS bash 3.2 and Linux. The hook part needs node; without it,
# only the CLAUDE.md block is added and it says so.
set -u

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
F="CLAUDE.md"
TAG="<!-- audit:auto"
END="<!-- /audit:auto -->"

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOK=".claude/hooks/audit-stop.sh"
SETTINGS=".claude/settings.json"
HOOK_CMD='bash "${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/audit-stop.sh"'

usage() { sed -n "16,18p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }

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

# The Stop hook: on when it's registered in .claude/settings.json and its script exists.
have_node() { command -v node >/dev/null 2>&1; }
hook_state() {
  have_node || { echo unknown; return; }
  r="$(node "$HERE/settings.mjs" "$SETTINGS" hook-status 2>/dev/null)"
  if [ "$r" = on ] && [ -f "$HOOK" ]; then echo on; elif [ "$r" = on ]; then echo broken; else echo off; fi
}
hook_render() {  # $1 = where to write the hook script
  # Remember where these helpers are, for sessions that don't find them elsewhere.
  # Only a path inside the project, written relative to it: the hook script is
  # committed, and a local home path must not end up in a (possibly public) repo.
  hint=""
  case "$HERE" in "$ROOT"/*) hint="${HERE#"$ROOT"/}" ;; esac
  esc="$(printf '%s' "$hint" | sed 's/[&|\\]/\\&/g')"
  sed "s|__AUDIT_HELPERS__|$esc|" "$HERE/stophook.sh" > "$1" && [ -s "$1" ]
}
# Is the project's hook script another version than this skill's? (The line that
# holds the helpers' folder may differ: it depends on where the skill ran from.)
hook_old() {
  [ -f "$HOOK" ] || return 1
  [ "$(grep -v 'plugins/cache' "$HERE/stophook.sh")" != "$(grep -v 'plugins/cache' "$HOOK")" ]
}
hook_on() {
  have_node || { echo "HOOK: not added (node isn't installed here); the CLAUDE.md block still asks for audits"; return 0; }
  if [ -L "$HOOK" ] || [ -L "$SETTINGS" ]; then echo "HOOK: not added ($HOOK or $SETTINGS is a link)"; return 0; fi
  mkdir -p .claude/hooks || return 0
  if ! hook_render "$HOOK"; then
    rm -f "$HOOK"; echo "HOOK: not added (couldn't write $HOOK)"; return 0
  fi
  chmod +x "$HOOK"
  r="$(node "$HERE/settings.mjs" "$SETTINGS" hook-add "$HOOK_CMD" 2>&1)"; rc=$?
  if [ "$rc" != 0 ]; then echo "HOOK: not added: ${r:-settings.mjs failed}"; rm -f "$HOOK"; return 0; fi
  echo "HOOK: on (Stop hook in $SETTINGS)"
}
hook_off() {
  have_node || { [ -f "$HOOK" ] && echo "HOOK: node isn't installed, so remove the audit-stop.sh entry from $SETTINGS by hand"; return 0; }
  r="$(node "$HERE/settings.mjs" "$SETTINGS" hook-remove)"; rc=$?
  if [ "$rc" = 2 ]; then echo "HOOK: not removed: $r"; return 0; fi
  rm -f "$HOOK"; rmdir .claude/hooks .claude 2>/dev/null
  [ "$r" = removed ] && echo "HOOK: off (removed from $SETTINGS)"
  return 0
}
hook_word() {
  case "$(hook_state)" in
    on) if hook_old; then echo "with an older Stop hook: run /audit auto on to update it"; else echo "with the Stop hook"; fi ;; broken) echo "Stop hook registered but its script is missing: run /audit auto on again" ;;
    unknown) echo "Stop hook not checked: node isn't installed" ;; *) echo "CLAUDE.md block only, no Stop hook" ;;
  esac
}

case "${1:-}" in
  status)
    case "$(state)" in on) echo "AUTO: on ($(hook_word))" ;;
      off) case "$(hook_state)" in
             on) echo "AUTO: partly on (Stop hook only; /audit auto on adds the CLAUDE.md block)" ;;
             broken) echo "AUTO: partly on (a Stop hook is registered but its script is missing; /audit auto off removes it)" ;;
             *) echo "AUTO: off" ;; esac ;;
      *) echo "AUTO: broken (the audit block in CLAUDE.md has lost its end marker; remove it by hand)" ;; esac ;;
  on)
    [ "$(state)" = broken ] && broken
    if is_on; then echo "AUTO: already on (CLAUDE.md)"; 
      if [ "$(hook_state)" != on ]; then hook_on
      elif hook_old && [ ! -L "$HOOK" ]; then hook_render "$HOOK" && echo "HOOK: updated ($HOOK)"; fi
      exit 0
    fi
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
    echo "AUTO: on (added to CLAUDE.md)"
    hook_on ;;
  off)
    [ "$(state)" = broken ] && broken
    if ! is_on; then echo "AUTO: already off"; hook_off; exit 0; fi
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
      echo "AUTO: off (removed CLAUDE.md, which only held the audit block)"; hook_off; exit 0
    fi
    [ "$rc" = 0 ] || { rm -f "$tmp"; exit 2; }
    cat "$tmp" > "$F"; rm -f "$tmp"
    echo "AUTO: off (removed from CLAUDE.md)"
    hook_off ;;
  *) usage ;;
esac
