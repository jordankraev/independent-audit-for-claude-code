#!/usr/bin/env bash
# audit/rules.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Keeps the project's audit rules in .claude/audit-rules.md (commit it with your
# work): things that must always hold, checked by every audit. One rule per line:
#   - [kind] The rule, in plain words. (BLOCKER)
# kind matches the finding kinds; the severity at the end is BLOCKER or FIX (FIX
# if left out).
#
# Usage:
#   rules.sh list                    the rules, numbered
#   rules.sh count                   how many rules there are
#   rules.sh brief                   the rules, for an auditor's brief
#   rules.sh add "[kind] Rule text (BLOCKER)"
#   rules.sh remove <number>         remove rule <number> (as list numbers it)
#   rules.sh suggest                 kinds of finding seen twice or more that no
#                                    rule covers and the owner hasn't declined
#   rules.sh decline <kind>          never suggest a rule for this kind again
# Works with macOS bash 3.2 and Linux.
set -u

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
R=".claude/audit-rules.md"
FND=".claude/audit-findings.md"
RULE_RE='^- \[[a-z0-9-]+\] '

usage() { sed -n "10,19p" "$0" | sed 's/^# \{0,1\}//'; exit 1; }

init() {
  [ -f "$R" ] && return 0
  mkdir -p .claude
  printf '%s\n' "# Audit rules" "" \
    "Things that must always hold in this project. Every /audit checks them." \
    "One rule per line: - [kind] The rule, in plain words. (BLOCKER or FIX)" "" > "$R"
}

slug() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g; s/--*/-/g; s/^-//; s/-$//' | cut -c1-30
}

list() {
  [ -f "$R" ] || { echo "No rules yet."; return 0; }
  if grep -qE "$RULE_RE" "$R"; then
    grep -E "$RULE_RE" "$R" | awk '{ sub(/^- /, ""); printf "%d. %s\n", NR, $0 }'
  else
    echo "No rules yet."
  fi
}

count() {
  [ -f "$R" ] || { echo 0; return 0; }
  grep -cE "$RULE_RE" "$R" || true
}

brief() {
  n="$(count)"
  if [ "$n" -eq 0 ]; then echo "PROJECT RULES: none"; return 0; fi
  echo "PROJECT RULES ($n) - check every change against each rule that applies; a break is a finding of the rule's kind and severity (FIX if none given):"
  list | sed 's/^/  /'
}

add() {
  text="$(printf '%s' "$*" | tr '\r\n\t' '   ' | sed 's/[[:space:]][[:space:]]*/ /g; s/^ //; s/ $//; s/^- //')"
  case "$text" in
    \[*\]\ ?*) ;;
    *) echo "A rule starts with its kind in brackets, e.g.: [auth-check] Every API route checks the signed-in user. (BLOCKER)"; exit 1 ;;
  esac
  kind="$(slug "$(printf '%s' "$text" | sed 's/^\[\([^]]*\)\].*/\1/')")"
  body="$(printf '%s' "$text" | sed 's/^\[[^]]*\] *//')"
  # The severity first (any case), then the length cap, so a long rule keeps it.
  sev=FIX
  if printf '%s' "$body" | grep -qiE '[(]blocker[)][[:space:]]*$'; then sev=BLOCKER; fi
  body="$(printf '%s' "$body" | sed -E 's/[[:space:]]*[(]([Bb][Ll][Oo][Cc][Kk][Ee][Rr]|[Ff][Ii][Xx])[)][[:space:]]*$//')"
  # Counted in bytes: 900 is about 300 letters in Cyrillic, more in Latin script.
  if [ "$(printf '%s' "$body" | LC_ALL=C wc -c | tr -d ' ')" -gt 900 ]; then
    echo "That rule is too long. Say it more briefly (a sentence or two)."; exit 1
  fi
  [ -n "$kind" ] && [ -n "$body" ] || { echo "The rule needs a kind and some text."; exit 1; }
  body="$body ($sev)"
  init
  if grep -qxF -- "- [$kind] $body" "$R"; then echo "That rule is already there."; return 0; fi
  printf -- '- [%s] %s\n' "$kind" "$body" >> "$R"
  echo "Added rule $(count): [$kind] $body"
}

remove() {
  n="${1:-}"
  case "$n" in ''|*[!0-9]*) usage ;; esac
  [ -f "$R" ] || { echo "No rules yet."; exit 1; }
  total="$(count)"
  [ "$n" -ge 1 ] && [ "$n" -le "$total" ] || { echo "There is no rule $n (there are $total)."; exit 1; }
  gone="$(grep -E "$RULE_RE" "$R" | sed -n "${n}p")"
  N="$n" RE="$RULE_RE" awk '$0 ~ ENVIRON["RE"] { k++; if (k == ENVIRON["N"] + 0) next } { print }' "$R" > "$R.tmp" && mv "$R.tmp" "$R"
  echo "Removed: ${gone#- }"
}

suggest() {
  [ -f "$FND" ] || return 0
  grep -E '^- \[[ x~]\] [0-9a-f]{5} [|] ' "$FND" | awk -F ' [|] ' '{ print $3 }' | sort | uniq -c \
    | while read -r c k; do
        [ "$c" -ge 2 ] || continue
        case "$k" in other|leftover|scope-creep) continue ;; esac
        if [ -f "$R" ]; then
          grep -qF -- "- [$k] " "$R" && continue
          grep -qF -- "<!-- declined: $k -->" "$R" && continue
        fi
        echo "$k $c"
      done
}

decline() {
  k="$(slug "${1:-}")"
  [ -n "$k" ] || usage
  init
  grep -qF -- "<!-- declined: $k -->" "$R" || printf '<!-- declined: %s -->\n' "$k" >> "$R"
  echo "Won't suggest a rule for $k again."
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  list) list ;;
  count) count ;;
  brief) brief ;;
  add) [ $# -gt 0 ] || usage; add "$@" ;;
  remove) remove "$@" ;;
  suggest) suggest ;;
  decline) decline "$@" ;;
  *) usage ;;
esac
