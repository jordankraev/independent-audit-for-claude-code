#!/usr/bin/env bash
# audit/setup.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Sets a project up for hands-free audits in one go:
#   1. automatic audits after each step (auto.sh on: CLAUDE.md block + Stop hook)
#   2. a copy of /audit in .github/audit/, so pull requests and other people's
#      sessions use the same checks
#   3. .github/workflows/independent-audit.yml: free checks plus an AI review on
#      every pull request, posted on the pull request
#   4. deny rules in .claude/settings.json, so the builder can't change the audit
#      record or the pull-request audit with its file-editing tools (the helpers
#      write them through scripts; a guard against quiet edits, not a lock)
#   5. the push guard in warn mode, on this computer (git hooks aren't pushed)
# It never commits, pushes or adds secrets: it ends with the steps only you can do.
#
# Usage:
#   setup.sh [--api-key] [--no-ci]   set up (or update the copy and workflow); the
#                                    review uses your Claude subscription token,
#                                    or a Claude API key with --api-key
#   setup.sh status                  what is set up
#   setup.sh off                     remove the workflow, the copy and the deny
#                                    rules, and turn automatic audits off
# Works with macOS bash 3.2 and Linux. Parts 1 and 4 need node.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2

COPY=".github/audit"
WF=".github/workflows/independent-audit.yml"
MARK="audit-for-claude-code"
SETTINGS=".claude/settings.json"
DENY="Edit(./.claude/audit-log.md) Edit(./.claude/audit-findings.md) Edit(./.claude/audit-rules.md) Edit(./.github/audit/**) Edit(./$WF)"

usage() { sed -n "17,23p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }
have_node() { command -v node >/dev/null 2>&1; }
# shellcheck disable=SC2086
deny() { have_node || { echo "node missing"; return 2; }; node "$HERE/settings.mjs" "$SETTINGS" "$1" $DENY; }

repo_url() {
  u="$(git remote get-url origin 2>/dev/null)" || return 1
  u="$(printf '%s' "$u" | sed -E 's#^git@github\.com:#https://github.com/#; s#^ssh://git@github\.com/#https://github.com/#; s#^https://[^@/]*@github\.com/#https://github.com/#; s#\.git$##')"
  case "$u" in https://github.com/*/*) echo "$u" ;; *) return 1 ;; esac
}

auth_of_workflow() { grep -q 'secrets.ANTHROPIC_API_KEY' "$WF" 2>/dev/null && echo api || echo oauth; }

# Where the skill's text and the auditor's instructions are: next to the helpers, or
# in their own places when the helpers were installed apart from the skill.
skill_md() { for a in "$SRC/SKILL.md" "$HOME/.claude/skills/audit/SKILL.md"; do [ -f "$a" ] && { echo "$a"; return; }; done; }
auditor_md() { for a in "$SRC/auditor.md" "$ROOT/.claude/agents/auditor.md" "$HOME/.claude/agents/auditor.md"; do [ -f "$a" ] && { echo "$a"; return; }; done; }

copy_skill() {
  if [ "$SRC" = "$ROOT/$COPY" ]; then echo "COPY: running from $COPY itself, left as it is"; return 0; fi
  SK="$(skill_md)"
  [ -n "$SK" ] || { echo "COPY: not made (the skill's SKILL.md wasn't found)"; return 1; }
  had=""; [ -d "$COPY" ] && had=1
  mkdir -p "$COPY/scripts" || return 1
  cp "$SK" "$COPY/SKILL.md"
  A="$(auditor_md)"; [ -n "$A" ] && cp "$A" "$COPY/auditor.md"
  # Same set of helpers as the skill: drop ones a newer version no longer has.
  for f in "$COPY"/scripts/*; do [ -e "$f" ] && [ ! -e "$HERE/$(basename "$f")" ] && rm -f "$f"; done
  cp "$HERE"/*.sh "$HERE"/*.mjs "$HERE"/*.yml "$HERE"/*.md "$COPY/scripts/" 2>/dev/null
  cat > "$COPY/README.md" <<EOF
# Independent audit (copy)

This folder is a copy of the /audit skill (audit-for-claude-code), used by
\`$WF\` to audit every pull request, and by Claude sessions that don't
have the skill. Don't edit it by hand: run \`/audit setup\` again to update it,
or \`/audit setup off\` to remove it.
EOF
  if [ -n "$had" ]; then echo "COPY: updated $COPY"; else echo "COPY: added $COPY"; fi
}

write_workflow() {  # $1 = oauth | api
  T="$HERE/audit-workflow.yml"
  [ -f "$T" ] || { echo "CI: not added (the workflow template is missing from the skill)"; return 1; }
  if [ -f "$WF" ] && ! grep -q "$MARK" "$WF"; then echo "CI: not changed ($WF exists and isn't /audit's)"; return 1; fi
  if [ "$1" = api ]; then S=ANTHROPIC_API_KEY; I=anthropic_api_key; HOW="a Claude API key from platform.claude.com"
  else S=CLAUDE_CODE_OAUTH_TOKEN; I=claude_code_oauth_token; HOW="your Claude subscription: run claude setup-token"; fi
  had=""; [ -f "$WF" ] && had=1
  mkdir -p .github/workflows || return 1
  sed -e "s|__SECRET__|$S|g" -e "s|__INPUT__|$I|g" -e "s|__SECRET_HOW__|$HOW|g" "$T" > "$WF"
  if [ -n "$had" ]; then echo "CI: updated $WF (secret: $S)"; else echo "CI: added $WF (secret: $S)"; fi
}

case "${1:-}" in
  status)
    bash "$HERE/auto.sh" status
    bash "$HERE/guard.sh" status 2>/dev/null | head -n 1
    if [ -f "$WF" ] && grep -q "$MARK" "$WF"; then
      S=CLAUDE_CODE_OAUTH_TOKEN; [ "$(auth_of_workflow)" = api ] && S=ANTHROPIC_API_KEY
      echo "CI: on ($WF, AI review needs the $S secret)"
    else echo "CI: off"; fi
    if [ -f "$COPY/SKILL.md" ]; then
      old=""
      if [ "$SRC" != "$ROOT/$COPY" ]; then
        SK="$(skill_md)"; [ -z "$SK" ] || cmp -s "$SK" "$COPY/SKILL.md" || old=1
        A="$(auditor_md)"; [ -z "$A" ] || cmp -s "$A" "$COPY/auditor.md" || old=1
        for f in "$HERE"/*; do cmp -s "$f" "$COPY/scripts/$(basename "$f")" || old=1; done
      fi
      if [ -n "$old" ]; then
        echo "COPY: $COPY is older or newer than this skill: run /audit setup to update it"
      else echo "COPY: $COPY up to date"; fi
    else echo "COPY: none"; fi
    case "$(deny deny-status 2>/dev/null)" in on) echo "DENY RULES: on" ;; off) echo "DENY RULES: off" ;; *) echo "DENY RULES: not checked (node missing)" ;; esac
    ;;
  off)
    if [ -f "$WF" ] && grep -q "$MARK" "$WF"; then rm -f "$WF"; echo "CI: removed $WF"; else echo "CI: none of /audit's to remove"; fi
    if [ -f "$COPY/SKILL.md" ] && [ "$SRC" != "$ROOT/$COPY" ]; then rm -rf "$COPY"; echo "COPY: removed $COPY"; fi
    rmdir .github/workflows .github 2>/dev/null
    r="$(deny deny-remove 2>/dev/null)"; [ -n "$r" ] && echo "DENY RULES: $r"
    bash "$HERE/auto.sh" off
    echo "GUARD: left as it is (/audit guard turns it off)"
    # Running from the project's own copy: removed last, on the line that ends the script.
    if [ -f "$COPY/SKILL.md" ]; then echo "COPY: removed $COPY"; rm -rf "$COPY"; rmdir .github 2>/dev/null; exit 0; fi
    ;;
  ""|--*)
    AUTH=""; CI=1
    for a in "$@"; do case "$a" in --api-key) AUTH=api ;; --no-ci) CI="" ;; *) usage ;; esac; done
    [ -n "$AUTH" ] || AUTH="$(auth_of_workflow)"
    bash "$HERE/auto.sh" on
    COPY_OK=""; copy_skill && COPY_OK=1
    WF_OK=""
    if [ -z "$CI" ]; then echo "CI: skipped (--no-ci)"
    elif [ -z "$COPY_OK" ]; then echo "CI: not added (the pull-request audit needs the copy in $COPY)"
    else write_workflow "$AUTH" && WF_OK=1; fi
    r="$(deny deny-add)"; rc=$?
    case "$rc" in 0) echo "DENY RULES: $r" ;; *) echo "DENY RULES: not added ($r)" ;; esac
    if [ "${CLAUDE_CODE_REMOTE:-}" = true ]; then
      echo "GUARD: skipped (a web session; git hooks only work on your own computer)"
    else
      # Also when it's already on: that repairs a hook whose guard.sh moved or is outdated.
      # Never weaken a guard that is set to strict.
      g="$(bash "$HERE/guard.sh" status 2>/dev/null)"
      case "$g" in
        *"from the shared hook"*)
          m=""; case "$g" in *strict*) m=--strict ;; esac
          # Refreshes the guard's script; its "add this line" is left out, as the line is there.
          bash "$HERE/guard.sh" on $m >/dev/null 2>&1; echo "GUARD: already on, from the shared hook" ;;
        *strict*) bash "$HERE/guard.sh" on --strict 2>&1 | sed 's/^/GUARD: /' ;;
        *) bash "$HERE/guard.sh" on 2>&1 | sed 's/^/GUARD: /' ;;
      esac
    fi
    S=CLAUDE_CODE_OAUTH_TOKEN; [ "$AUTH" = api ] && S=ANTHROPIC_API_KEY
    echo "YOUR TURN:"
    echo "- Commit and push CLAUDE.md, .claude/ and .github/ so every session and pull request uses them."
    if [ -n "$WF_OK" ]; then
      U="$(repo_url)" && SU="$U/settings/secrets/actions/new" || SU="the repository's Settings > Secrets and variables > Actions > New repository secret"
      if [ "$AUTH" = api ]; then
        echo "- For the AI review on pull requests, add a Claude API key as the secret ANTHROPIC_API_KEY: $SU"
      else
        echo "- For the AI review on pull requests: on your computer run 'claude setup-token', then add the token as the secret CLAUDE_CODE_OAUTH_TOKEN: $SU"
      fi
      echo "- Until then, pull requests get the free checks only (tests, build, secret scan)."
    fi
    ;;
  *) usage ;;
esac
