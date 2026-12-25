#!/usr/bin/env bash
# audit/stophook.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# A Claude Code Stop hook. "/audit auto on" copies it to .claude/hooks/audit-stop.sh
# and registers it in .claude/settings.json; "/audit auto off" removes both.
#
# When Claude is about to end its turn and there is unaudited code since the
# last audit, it asks Claude, once, to run /audit if a step of the plan has just
# finished. Claude still decides: in the middle of a step, after a small fix or
# a question, or when the user said to skip, it simply stops. The hook never
# runs an audit itself, never asks twice for the same work, and stays silent
# when anything it needs is missing, so it can't get in the way of building.
#
# It asks when there is code (not only styling or text) since the last audit
# and either a new commit was made since it last asked, or the unaudited work
# grew by AUDIT_AUTO_LINES lines (default 300) since it last asked.
# Env: AUDIT_AUTO=0         off for this session
#      AUDIT_AUTO_LINES=n   the growth that counts as a step without a commit
# Works with macOS bash 3.2 and Linux.
set -u

IN="$(cat 2>/dev/null || true)"
case "${AUDIT_AUTO:-1}" in 0|off|no|false) exit 0 ;; esac
# Never inside CI (the pull-request audit runs Claude Code in the checkout too).
[ "${GITHUB_ACTIONS:-}" = true ] || [ "${CI:-}" = true ] && exit 0
# Claude is already carrying on because of a Stop hook: never block twice in a row.
printf '%s' "$IN" | tr -d '\n' | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true' && exit 0

[ -n "${CLAUDE_PROJECT_DIR:-}" ] && cd "$CLAUDE_PROJECT_DIR" 2>/dev/null
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
cd "$ROOT" || exit 0

# A merge, rebase or cherry-pick in progress is not the end of a step.
for x in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do [ -f "$(git rev-parse --git-path "$x")" ] && exit 0; done
for x in rebase-merge rebase-apply; do [ -d "$(git rev-parse --git-path "$x")" ] && exit 0; done

# The helpers: the project's own copy (from /audit setup), then the usual
# places, then the project-relative folder that installed it (filled in by auto.sh
# only when the helpers live inside the project, so no local path gets committed).
H=""
for d in .github/audit/scripts .claude/skills/audit/scripts "$HOME/.claude/skills/audit/scripts" \
         "$HOME/.claude/audit" "$HOME"/.claude/skills/synced/*/audit/scripts \
         "$HOME"/.claude/plugins/cache/*/independent-audit/*/skills/audit/scripts "__AUDIT_HELPERS__"; do
  [ -f "$d/collect.sh" ] && { H="$d"; break; }
done
[ -n "$H" ] || exit 0

OUT="$(bash "$H/collect.sh" --scope 2>/dev/null)" || exit 0
val() { printf '%s\n' "$OUT" | sed -n "s/^$1: //p" | head -n 1; }
case "$(val STATUS)" in "") ;; *) exit 0 ;; esac          # nothing to audit, or not ready
[ "$(val CHANGE_KIND)" = code ] || exit 0                   # only styling or text changed
BASE="$(val BASE | cut -d' ' -f1)"; [ -n "$BASE" ] || exit 0
SIZE="$(val SIZE)"                                          # e.g. MEDIUM (240 lines, 6 files)
case "$SIZE" in "NO CODE"*) exit 0 ;; esac                  # only lockfiles, build output, media
LINES="$(printf '%s' "$SIZE" | sed -n 's/.*(\([0-9][0-9]*\) lines.*/\1/p')"; LINES="${LINES:-0}"

# An audit that ran after every change listed here (a failed audit waiting for
# its fixes, or one that just finished) already covers this work. Quick, UI and
# partial audits don't review all of it, so they don't count.
LOG=".claude/audit-log.md"
LAST=""; [ -f "$LOG" ] && LAST="$(grep '^- ' "$LOG" | tail -n 1)"
COVERS=""; case "$LAST" in *"· PASS ·"*|*"· NOTES ·"*|*"· FAIL ·"*|*"· ACCEPT ·"*|*"· STOPPED ·"*) COVERS=1 ;; esac
if [ -n "$COVERS" ]; then
  newer=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$f" ] && [ "$f" -nt "$LOG" ] && { newer=1; break; }
  done <<EOF
$( { git -c core.quotePath=false diff --name-only "$BASE" -- . 2>/dev/null; git -c core.quotePath=false ls-files -o --exclude-standard 2>/dev/null; } | grep -v '^\.claude/audit-' )
EOF
  [ -n "$newer" ] || exit 0
fi

HEAD_NOW="$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
COMMITS=0
[ "$HEAD_NOW" != none ] && COMMITS="$(git rev-list --count "$BASE..HEAD" 2>/dev/null || echo 0)"

STATE="$(git rev-parse --git-path audit-autostop)"
L_BASE=""; L_HEAD=""; L_LINES=0
[ -f "$STATE" ] && read -r L_BASE L_HEAD L_LINES < "$STATE" 2>/dev/null
[ "$L_BASE" = "$BASE" ] || { L_HEAD=""; L_LINES=0; }
case "$L_LINES" in ''|*[!0-9]*) L_LINES=0 ;; esac
LIM="${AUDIT_AUTO_LINES:-300}"; case "$LIM" in ''|*[!0-9]*) LIM=300 ;; esac

ASK=""
[ "$COMMITS" -gt 0 ] && [ "$HEAD_NOW" != "$L_HEAD" ] && ASK=1
[ "$LINES" -ge "$LIM" ] && [ "$LINES" -ge $((L_LINES + LIM)) ] && ASK=1
[ -n "$ASK" ] || exit 0

printf '%s %s %s\n' "$BASE" "$HEAD_NOW" "$LINES" > "$STATE" 2>/dev/null

WHAT="$SIZE"
[ "$COMMITS" -gt 0 ] && WHAT="$WHAT, $COMMITS new commit(s)"
WHAT="$(printf '%s' "$WHAT" | tr -d '"\\')"
printf '{"decision":"block","reason":"%s"}\n' "Audit check: there is unaudited work since the last audit ($WHAT). If you have just finished a step of the build plan (a feature or task that is done), tell the user in one line that you are running the audit, then run the audit skill (/audit). If you are in the middle of a step, made only a small fix, answered a question, or the user said to skip the audit, end your turn as you were about to; this check won't ask again for the same work."
exit 0
