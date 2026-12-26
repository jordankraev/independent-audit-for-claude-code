#!/usr/bin/env bash
# audit/ci.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# The pull-request side of /audit: used by .github/workflows/independent-audit.yml, which
# /audit setup adds. Runs on GitHub's runner, never on your computer.
#
# Usage:
#   ci.sh checks <collect output>   read the free checks; prints key=value lines for
#                                   $GITHUB_OUTPUT (status, base, review, fail, secrets)
#                                   and writes the job summary
#   ci.sh comment [file | text]     post or update the audit's one summary comment on
#                                   the pull request (from a file, the text, or stdin)
#   ci.sh verdict <PASS|NOTES|FAIL> "summary"
#                                   record the review's verdict for the gate step
#   ci.sh gate                      the last step: fails the check on a FAIL verdict,
#                                   failing free checks or a flagged secret, and comments
#                                   when there was no AI review to do it
# Env (set by the workflow): GITHUB_*, GH_TOKEN, and for gate:
#   CHECKS_FAIL, CHECKS_REVIEW, HAS_CLAUDE, REVIEW_OUTCOME, AUDIT_COLLECT
set -u

MARK="<!-- audit-for-claude-code -->"
# Working files live in .audit-ci/ inside the checkout, so Claude's tools can reach them.
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
NOTE="$ROOT/.audit-ci/note.txt"
VFILE="${AUDIT_VERDICT_FILE:-$ROOT/.audit-ci/verdict.txt}"
summary() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && printf '%s\n' "$@" >> "$GITHUB_STEP_SUMMARY"; return 0; }
val() { sed -n "s/^$1: //p" "$2" 2>/dev/null | head -n 1; }

pr_number() {
  if [ -n "${PR_NUMBER:-}" ]; then echo "$PR_NUMBER"; return; fi
  [ -f "${GITHUB_EVENT_PATH:-}" ] && jq -r '.pull_request.number // empty' "$GITHUB_EVENT_PATH" 2>/dev/null
}

find_comment() {  # id of the audit's earlier summary comment, if any
  PR="$(pr_number)"; REPO="${GITHUB_REPOSITORY:-}"
  [ -n "$PR" ] && [ -n "$REPO" ] && command -v gh >/dev/null 2>&1 || return 0
  gh api --paginate "repos/$REPO/issues/$PR/comments?per_page=100" --jq ".[] | select(.body | contains(\"$MARK\")) | .id" 2>/dev/null | tail -n 1
}

post_comment() {  # $1 = body
  PR="$(pr_number)"; REPO="${GITHUB_REPOSITORY:-}"
  [ -n "$PR" ] && [ -n "$REPO" ] || { echo "No pull request here; comment not posted."; return 1; }
  command -v gh >/dev/null 2>&1 || { echo "gh is missing; comment not posted."; return 1; }
  body="$(printf '%s\n\n%s\n' "$MARK" "$1")"
  # e.g. "this pull request changes the audit itself", written by the workflow.
  [ -s "$NOTE" ] && body="$(printf '%s\n\n%s' "$body" "$(cat "$NOTE")")"
  id="$(find_comment)"
  if [ -n "$id" ]; then
    gh api -X PATCH "repos/$REPO/issues/comments/$id" -f body="$body" >/dev/null && echo "Updated the audit comment."
  else
    gh api -X POST "repos/$REPO/issues/$PR/comments" -f body="$body" >/dev/null && echo "Posted the audit comment."
  fi
}

case "${1:-}" in
  checks)
    F="${2:-}"; [ -f "$F" ] || { echo "status=MISSING"; echo "review=no"; echo "fail=yes"; exit 0; }
    STATUS="$(val STATUS "$F")"; SECRETS="$(val SECRETS_FLAGGED "$F")"; FAILED="$(val CHECKS_FAILED "$F")"
    case "$SECRETS" in ''|*[!0-9]*) SECRETS=0 ;; esac
    REVIEW=no; FAIL=no
    case "$STATUS" in
      READY_FOR_REVIEW) REVIEW=yes ;;
      CHECKS_FAILED) FAIL=yes ;;
      NOTHING_TO_AUDIT|DEPS_ONLY) ;;
      *) FAIL=yes ;;   # NOT_A_GIT_REPO, SNAPSHOT_FAILED, BAD_AUDIT_BASE or no STATUS at all
    esac
    [ "$SECRETS" -gt 0 ] && FAIL=yes
    echo "status=$STATUS"; echo "base=$(val BASE "$F" | cut -d' ' -f1)"
    echo "review=$REVIEW"; echo "fail=$FAIL"; echo "secrets=$SECRETS"
    summary "### Audit: free checks" "" "- Status: \`${STATUS:-none}\`" "- Size: $(val SIZE "$F")" \
      "- Checks that broke: ${FAILED:--}" "- Possible secrets: $SECRETS" "- AI review: $([ "$REVIEW" = yes ] && echo next || echo not needed or not possible)"
    ;;
  comment)
    shift
    if [ $# -eq 1 ] && [ -f "$1" ]; then text="$(cat "$1")"; elif [ $# -gt 0 ]; then text="$*"; else text="$(cat)"; fi
    [ -n "$(printf '%s' "$text" | tr -d ' \n\t')" ] || { echo "Nothing to post."; exit 1; }
    post_comment "$text"
    ;;
  verdict)
    V="${2:-}"; case "$V" in PASS|NOTES|FAIL) ;; PASS_WITH_NOTES) V=NOTES ;; *) echo "usage: ci.sh verdict <PASS|NOTES|FAIL> \"summary\""; exit 1 ;; esac
    mkdir -p "$(dirname "$VFILE")"
    printf '%s %s\n' "$V" "${3:-}" > "$VFILE" && echo "Verdict recorded: $V"
    summary "### Audit verdict: $V" "" "${3:-}"
    ;;
  gate)
    F="${AUDIT_COLLECT:-$ROOT/.audit-ci/collect.txt}"
    # A passing run with no review to post: replace an earlier run's comment, so a
    # pull request doesn't keep showing a FAIL that has since been fixed.
    clear_old() { { [ -s "$NOTE" ] || [ -n "$(find_comment)" ]; } && post_comment "**Audit: $1**" || true; }
    if [ "${CHECKS_FAIL:-no}" = yes ] && [ ! -s "$VFILE" ]; then
      # Stopped before any AI review: say why on the pull request.
      FAILED="$(val CHECKS_FAILED "$F")"; SECRETS="$(val SECRETS_FLAGGED "$F")"; STATUS="$(val STATUS "$F")"
      where="$(awk '/secrets: .* at:$/ {on=1; next} on && /^    [^ ]/ {print "- `" substr($0,5) "`"; next} {on=0}' "$F" 2>/dev/null | sed 's/ fp:[0-9a-f]*`$/`/')"
      msg="**Audit: FAIL** (free checks, no AI review)"
      [ -n "$FAILED" ] && [ "$FAILED" != "-" ] && msg="$msg

Checks that fail on this pull request: **$FAILED**. They may have been failing before it too; the job log shows the errors."
      [ "${SECRETS:-0}" != 0 ] && [ -n "$SECRETS" ] && msg="$msg

Possible secrets added (values hidden):
$where

Move them to environment variables or secrets and rotate any real key."
      case "$STATUS" in READY_FOR_REVIEW|CHECKS_FAILED|"") ;; *) msg="$msg

The audit couldn't start: \`$STATUS\`." ;; esac
      [ "${HAS_CLAUDE:-false}" = true ] || msg="$msg

_The AI review is off: add the \`${AUDIT_SECRET:-CLAUDE_CODE_OAUTH_TOKEN}\` repository secret to turn it on._"
      post_comment "$msg" || true
      echo "::error::Audit failed before the AI review. Checks that fail: ${FAILED:--}. Possible secrets: ${SECRETS:-0}."
      exit 1
    fi
    if [ -s "$VFILE" ]; then
      read -r V REST < "$VFILE"
      if [ "$V" = FAIL ]; then echo "::error::Audit verdict FAIL: $REST"; exit 1; fi
      if [ "${CHECKS_FAIL:-no}" = yes ]; then echo "::error::The free checks failed (failing checks or a possible secret), whatever the review says ($V)."; exit 1; fi
      echo "Audit verdict: $V $REST"; exit 0
    fi
    if [ -z "${CHECKS_REVIEW:-}" ]; then
      # The checks job gave no result: installing the packages failed, or it was stopped.
      post_comment "**Audit: couldn't run.** The free checks didn't finish (often a failed package install), so this pull request isn't audited. The job log shows why." || true
      echo "::error::The free checks didn't finish, so this pull request isn't audited."
      exit 1
    fi
    if [ "${CHECKS_REVIEW:-no}" = yes ] && [ "${HAS_CLAUDE:-false}" = true ]; then
      echo "::error::The AI review didn't finish (${REVIEW_OUTCOME:-unknown}), so this pull request isn't audited. Re-run the job."
      exit 1
    fi
    if [ "${CHECKS_REVIEW:-no}" = yes ]; then
      echo "::notice::Free checks passed. The AI review is off: add the ${AUDIT_SECRET:-CLAUDE_CODE_OAUTH_TOKEN} repository secret to turn it on."
      summary "" "AI review off: add the \`${AUDIT_SECRET:-CLAUDE_CODE_OAUTH_TOKEN}\` repository secret."
      clear_old "free checks pass (no AI review: add the \`${AUDIT_SECRET:-CLAUDE_CODE_OAUTH_TOKEN}\` secret to turn it on)"
    else
      case "$(val STATUS "$F")" in
        DEPS_ONLY) clear_old "free checks pass; only packages, build output or media changed, so there is no code to review" ;;
        *) clear_old "nothing to review" ;;
      esac
    fi
    exit 0
    ;;
  *) sed -n "7,19p" "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
