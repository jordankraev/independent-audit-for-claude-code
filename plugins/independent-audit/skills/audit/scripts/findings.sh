#!/usr/bin/env bash
# audit/findings.sh - part of /audit for Claude Code (audit-for-claude-code).
#
# Keeps every audit finding in .claude/audit-findings.md (commit it with your
# work), so later audits know what is still open, what was fixed and what the
# owner decided to leave.
#
# Usage:
#   findings.sh add          read findings from stdin, one per line:
#                              SEVERITY|kind|file:line|summary
#                            SEVERITY is BLOCKER, FIX or NIT; kind is a short slug
#                            such as auth-check. Prints "ID SEVERITY where" per line.
#                            AUDIT_SNAP=<SNAPSHOT> tags them with the audit they came from.
#   findings.sh set <fixed|accepted|open> <ID>... [-- note]   (a fixed note "undone: ..."
#                            means the change that caused it was undone)
#   findings.sh retag <snap> <ID>...   mark open findings as checked by that audit
#                            (a recheck found them still open)
#   findings.sh carry <from-snap> <to-snap>   every open finding of one audit moves
#                            to another (after a stage of fixes is checked)
#   findings.sh sync <source> <checked-file>   stdin: what that check found now (as
#                            for add). Open findings at "<source>:<page>" for a page
#                            listed in checked-file that it no longer finds are
#                            marked fixed; then the new ones are added.
#   findings.sh list [open|accepted|fixed|all]       (default: open)
#   findings.sh count [open|blockers|accepted|fixed|all]
#   findings.sh brief [snap [ID...]]  the known findings, for an auditor's brief;
#                            with the last audit's snapshot, its open findings are
#                            listed apart as the ones to recheck; with IDs (fixing in
#                            stages), only those are rechecked and the rest of that
#                            audit's are listed as left for later stages
#   findings.sh report       the project's audit track record, from the log and findings
#   findings.sh kinds        how often each kind of finding has come up
#   findings.sh repeats <kind>   how many findings of that kind exist
# Works with macOS bash 3.2 and Linux.
set -u

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not a git repo"; exit 2; }
cd "$ROOT" || exit 2
F=".claude/audit-findings.md"
TODAY="$(date '+%Y-%m-%d')"
LINE_RE='^- \[[ x~]\] [0-9a-f]{5} [|] (BLOCKER|FIX|NIT) [|] '

usage() {
  sed -n "8,33p" "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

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

# After a merge the same finding can appear twice; keep the decided line
# (fixed or accepted) over the open one, and the first otherwise.
dedupe() {
  [ -f "$F" ] || return 0
  awk -F ' [|] ' '
    /^- \[[ x~]\] [0-9a-f]+ [|] / { id = substr($1, 7); n++; L[n] = $0; I[n] = id
      if (!(id in best) || (substr(L[best[id]], 4, 1) == " " && substr($0, 4, 1) != " ")) best[id] = n; next }
    { n++; L[n] = $0; I[n] = "" }
    END { for (i = 1; i <= n; i++) if (I[i] == "" || best[I[i]] == i) print L[i] }' "$F" > "$F.tmp" || { rm -f "$F.tmp"; return 0; }
  if cmp -s "$F" "$F.tmp"; then rm -f "$F.tmp"; else mv "$F.tmp" "$F"; fi   # write only when something was folded
}

init() {
  attrs
  [ -f "$F" ] && return 0
  mkdir -p .claude
  printf '%s\n' "# Audit findings" "" \
    "Written by /audit. Commit it with your work." \
    "[ ] open, [x] fixed, [~] accepted (the owner chose to leave it; it isn't reported again)." \
    "Each line: ID | severity | kind | where | finding | dates" "" > "$F"
}

# Anything that looks like a key, token or password is replaced by [redacted]:
# findings are committed and shown to later auditors, so a value quoted in one
# (by an auditor, or from a web page in the UI check) must not end up there.
redact() {
  LC_ALL=C sed -E \
    -e 's/(^|[^A-Za-z0-9_])(sk-|sk_live_|sk_test_|rk_live_|rk_test_)[A-Za-z0-9_-]{8,}/\1\2[redacted]/g' \
    -e 's/(^|[^A-Za-z0-9_])AKIA[0-9A-Z]{16}/\1AKIA[redacted]/g' \
    -e 's/(^|[^A-Za-z0-9_])AIza[0-9A-Za-z_-]{30,}/\1AIza[redacted]/g' \
    -e 's/(^|[^A-Za-z0-9_])(gh[pousr]_)[A-Za-z0-9]{20,}/\1\2[redacted]/g' \
    -e 's/(^|[^A-Za-z0-9_])(xox[abprs]-)[A-Za-z0-9-]{10,}/\1\2[redacted]/g' \
    -e 's/(^|[^A-Za-z0-9_])(re_)[A-Za-z0-9_]{20,}/\1\2[redacted]/g' \
    -e 's/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(\.[A-Za-z0-9_-]*)?/[redacted]/g' \
    -e "s/(([Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Pp][Aa][Ss][Ss][Ww]([Oo][Rr])?[Dd]|[Tt][Oo][Kk][Ee][Nn]|[Aa][Uu][Tt][Hh][_-]?[Kk][Ee][Yy])[A-Za-z0-9_]*[\"']?[[:space:]]*[:=][[:space:]]*[\"']?)[^\"'[:space:]&,;)]{12,}/\\1[redacted]/g" \
    -e 's#(://[^/:@ ]*:)[^@/ ]+@#\1[redacted]@#g' \
    -e 's/([?&;]([Cc]ode|[Ss]ession[A-Za-z_]*|[Ss]ig|[Ss]ignature|[Ss]tate|[A-Za-z_]*[Tt]oken|[Kk]ey|[Aa]uth[A-Za-z_]*|[Pp]assword|[Oo]tp)=)[^&#[:space:]/]{8,}/\1[redacted]/g'
}

TRAIL="$(printf '[\300-\377][\200-\277]*')"   # an unfinished UTF-8 character at the end
# One line of plain text: no newlines, tabs, pipes or backticks; secrets redacted;
# trimmed; capped at $2 bytes without cutting a character (Cyrillic) in half.
clean() {
  c="$(printf '%s' "$1" | tr '\r\n\t' '   ' \
    | sed 's/|/\//g; s/`//g; s/[[:space:]][[:space:]]*/ /g; s/^ //; s/ $//' | redact)"
  if [ "$(printf '%s' "$c" | LC_ALL=C wc -c | tr -d ' ')" -gt "$2" ]; then
    c="$(printf '%s' "$c" | LC_ALL=C cut -b1-"$2" | LC_ALL=C sed "s/$TRAIL\$//")"
  fi
  printf '%s' "$c"
}

# The place without the screen sizes a UI finding was seen at, so "ui:/p (phone)"
# and "ui:/p (desktop + phone)" are the same place.
PLACE_FN='function place(w) { if (w ~ /^(ui|look):/) sub(/ \([a-z +]+\)$/, "", w); return w }'

valid() { case "${1:-open}" in open|accepted|fixed|all|blockers) return 0 ;; *) usage ;; esac; }

pattern() {
  case "${1:-open}" in
    open)     echo '^- \[ \] ' ;;
    accepted) echo '^- \[~\] ' ;;
    fixed)    echo '^- \[x\] ' ;;
    all)      echo '^- \[[ x~]\] ' ;;
    blockers) echo '^- \[ \] [0-9a-f]{5} [|] BLOCKER [|] ' ;;
  esac
}

add() {
  if [ -n "${AUDIT_SNAP:-}" ] && ! printf '%s' "$AUDIT_SNAP" | grep -qE '^[0-9a-f]{7,40}$'; then
    echo "AUDIT_SNAP must be the snapshot's hash (got: $(printf '%s' "$AUDIT_SNAP" | cut -c1-40)). Nothing was added." >&2; exit 1
  fi
  init
  while IFS= read -r l || [ -n "$l" ]; do
    [ -n "$(clean "$l" 10)" ] || continue
    sev="$(printf '%s' "$l" | cut -d'|' -f1 | tr -d ' ' | tr '[:lower:]' '[:upper:]')"
    case "$sev" in BLOCKER|FIX|NIT) ;; *)
      echo "skipped (severity must be BLOCKER, FIX or NIT): $l" >&2; continue ;;
    esac
    kind="$(printf '%s' "$l" | cut -d'|' -f2 | tr '[:upper:]' '[:lower:]' \
      | sed 's/[^a-z0-9-]/-/g; s/--*/-/g; s/^-//; s/-$//' | cut -c1-30)"
    [ -n "$kind" ] || kind=other
    where="$(clean "$(printf '%s' "$l" | cut -d'|' -f3)" 200)"
    [ -n "$where" ] || where="-"
    summary="$(clean "$(printf '%s' "$l" | cut -d'|' -f4-)" 400)"
    [ -n "$summary" ] || { echo "skipped (no summary): $l" >&2; continue; }

    dup="$(W="$where" S="$summary" awk -F ' [|] ' "$PLACE_FN"'
      /^- \[ \] / && place($4) == place(ENVIRON["W"]) && $5 == ENVIRON["S"] { print substr($1, 7); exit }' "$F")"
    if [ -n "$dup" ]; then echo "$dup $sev $where (already open)"; continue; fi
    # The owner already decided to leave this: the very same finding (for the UI
    # check, at whatever screen size), or for a flagged secret the same value in
    # the same file (its fp: fingerprint) or the same place.
    fp="$(printf '%s' "$summary" | grep -oE 'fp:[0-9a-f]{7}' | head -n 1)"
    acc="$(W="$where" K="$kind" S="$summary" FP="$fp" awk -F ' [|] ' "$PLACE_FN"'
      function file(w) { sub(/:[0-9]+$/, "", w); return w }
      /^- \[~\] / && $3 == ENVIRON["K"] {
        if (ENVIRON["K"] == "secret") {
          if ($4 == ENVIRON["W"] || (ENVIRON["FP"] != "" && file($4) == file(ENVIRON["W"]) && index($5, ENVIRON["FP"]))) { print substr($1, 7); exit }
        } else if (place($4) == place(ENVIRON["W"]) && $5 == ENVIRON["S"]) { print substr($1, 7); exit }
      }' "$F")"
    if [ -n "$acc" ] && [ "$where" != "-" ]; then echo "$acc $sev $where (accepted earlier - not added)"; continue; fi

    id=""
    while [ -z "$id" ] || grep -aq "^- \[.\] $id " "$F"; do
      id="$(printf '%s %s %s %s' "$where" "$summary" "$(date +%s)" "$RANDOM" | git hash-object --stdin | cut -c1-5)"
    done
    tag=""; [ -n "${AUDIT_SNAP:-}" ] && tag=" @$(printf '%s' "$AUDIT_SNAP" | cut -c1-7)"
    printf -- '- [ ] %s | %s | %s | %s | %s | found %s%s\n' "$id" "$sev" "$kind" "$where" "$summary" "$TODAY" "$tag" >> "$F"
    echo "$id $sev $where"
  done
}

setst() {
  st="${1:-}"; shift || true
  case "$st" in fixed|accepted|open) ;; *) usage ;; esac
  ids=""; note=""
  while [ $# -gt 0 ]; do
    if [ "$1" = "--" ]; then shift; note="$(clean "$*" 200)"; break; fi
    ids="$ids $1"; shift
  done
  [ -n "$ids" ] || usage
  [ -f "$F" ] || { echo "No findings recorded yet."; exit 1; }
  rc=0
  ok_ids=""
  for id in $ids; do
    case "$id" in
      [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
      *) echo "Not a finding ID: $id (IDs are 5 characters, 0-9 and a-f)"; rc=1; continue ;;
    esac
    if ! grep -aqE "^- \[[ x~]\] $id [|] " "$F"; then echo "No finding with ID $id"; rc=1; else ok_ids="$ok_ids $id"; fi
  done
  ids="$ok_ids"; [ -n "$ids" ] || return 1
  IDS=" $ids " ST="$st" D="$TODAY" NOTE="$note" awk -F ' [|] ' '
    /^- \[[ x~]\] [0-9a-f]+ [|] / {
      id = substr($1, 7)
      if (index(ENVIRON["IDS"], " " id " ")) {
        st = ENVIRON["ST"]
        box = (st == "fixed") ? "x" : ((st == "accepted") ? "~" : " ")
        line = "- [" box "] " id
        for (i = 2; i <= 6 && i <= NF; i++) line = line " | " $i
        if (st == "fixed") line = line " | fixed " ENVIRON["D"] (ENVIRON["NOTE"] != "" ? ": " ENVIRON["NOTE"] : "")
        if (st == "accepted") line = line " | accepted " ENVIRON["D"] (ENVIRON["NOTE"] != "" ? ": " ENVIRON["NOTE"] : "")
        print line; next
      }
    }
    { print }' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  for id in $ids; do grep -aqE "^- \[[ x~]\] $id [|] " "$F" && echo "$id: $st"; done
  return $rc
}

sync() {
  src="$(printf '%s' "${1:-}" | tr -cd 'a-z0-9-')"; chk="${2:-}"
  [ -n "$src" ] && [ -f "$chk" ] || usage
  init
  cur="$(mktemp 2>/dev/null || mktemp -t audit-sync)"
  # The places and summaries found now, cleaned the same way add cleans them.
  while IFS= read -r l || [ -n "$l" ]; do
    [ -n "$(clean "$l" 10)" ] || continue
    printf '%s\t%s\n' "$(clean "$(printf '%s' "$l" | cut -d'|' -f3)" 200)" "$(clean "$(printf '%s' "$l" | cut -d'|' -f4-)" 400)"
    printf '%s\n' "$l" >> "$cur.lines"
  done > "$cur"
  gone="$(SRC="$src:" awk -F ' [|] ' "$PLACE_FN"'
    FILENAME == ARGV[1] { checked[$0] = 1; next }
    FILENAME == ARGV[2] { split($0, a, "\t"); now[place(a[1]) "\t" a[2]] = 1; next }
    /^- \[ \] [0-9a-f]+ [|] / && index($4, ENVIRON["SRC"]) == 1 {
      page = substr($4, length(ENVIRON["SRC"]) + 1); sub(/ \([a-z +]+\)$/, "", page)
      if ((page in checked) && !((place($4) "\t" $5) in now)) print substr($1, 7)
    }' "$chk" "$cur" "$F")"
  [ -n "$gone" ] && setst fixed $gone >/dev/null && echo "FIXED (no longer found): $(echo $gone)"
  [ -f "$cur.lines" ] && add < "$cur.lines"
  rm -f "$cur" "$cur.lines"
  return 0
}

retag() {
  t="$(printf '%s' "${1:-}" | cut -c1-7)"; [ -n "$t" ] || usage; shift
  [ $# -gt 0 ] || usage
  [ -f "$F" ] || { echo "No findings recorded yet."; exit 1; }
  IDS=" $* " T="@$t" awk -F ' [|] ' '
    /^- \[ \] [0-9a-f]+ [|] / {
      id = substr($1, 7)
      if (index(ENVIRON["IDS"], " " id " ")) {
        f = $6; sub(/ @[0-9a-f]+$/, "", f)
        line = $1; for (i = 2; i <= NF; i++) line = line " | " (i == 6 ? f " " ENVIRON["T"] : $i)
        print line; next
      }
    }
    { print }' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  echo "Retagged: $*"
}

# Open findings tagged with one audit are moved to another: after a stage's
# check, the findings it didn't fix (later stages, skipped, not chosen) stay in
# the next recheck.
carry() {
  f7="$(printf '%s' "${1:-}" | cut -c1-7)"; t7="$(printf '%s' "${2:-}" | cut -c1-7)"
  [ -n "$f7" ] && [ -n "$t7" ] || usage
  [ -f "$F" ] || { echo "Carried: 0"; return 0; }
  ids="$(grep -aE '^- \[ \] [0-9a-f]{5} [|] ' "$F" | grep -aE -- " @$f7\$" | cut -c7-11 | tr '\n' ' ')"
  [ -n "$(echo $ids)" ] || { echo "Carried: 0"; return 0; }
  retag "$t7" $ids >/dev/null && echo "Carried: $(echo $ids | wc -w | tr -d ' ')"
}

list() {
  valid "${1:-open}"; re="$(pattern "${1:-open}")"
  [ -f "$F" ] || { echo "No findings recorded yet."; return 0; }
  grep -aE "$re" "$F" || echo "None."
}

count() {
  valid "${1:-open}"; re="$(pattern "${1:-open}")"
  [ -f "$F" ] || { echo 0; return 0; }
  grep -acE "$re" "$F" || true
}

brief() {
  [ -f "$F" ] || { echo "KNOWN FINDINGS: none"; return 0; }
  a="$(count accepted)"
  if [ -n "${1:-}" ]; then
    t="@$(printf '%s' "$1" | cut -c1-7)"; shift
    mine="$(grep -aE '^- \[ \] ' "$F" | grep -aE -- " $t\$| found [0-9-]+\$")"
    later=""
    if [ $# -gt 0 ]; then
      # Fixing in stages: only this stage's findings are rechecked now. IDs may
      # come as "[a3f9c]" or "a3f9c," (copied from a report).
      set -- $(printf '%s ' "$@" | tr -c '0-9a-f\n' ' ')
      for id in "$@"; do grep -aqE "^- \[ \] $id [|] " "$F" || echo "Not an open finding, ignored: $id" >&2; done
      ids=" $* "; re=""
      while IFS= read -r l; do
        [ -n "$l" ] || continue
        id="$(printf '%s' "$l" | cut -c7-11)"
        case "$ids" in *" $id "*) re="$re$l
" ;; *) later="$later$l
" ;; esac
      done <<FEND
$mine
FEND
      # Listed IDs that are open but carry another tag are rechecked too.
      for id in $*; do
        printf '%s' "$re" | grep -aq "^- \[ \] $id " && continue
        l="$(grep -aE "^- \[ \] $id [|] " "$F" | head -n 1)"; [ -n "$l" ] && re="$re$l
"
      done
      re="$(printf '%s' "$re" | sed '/^$/d')"; later="$(printf '%s' "$later" | sed '/^$/d')"
      echo "TO RECHECK - this stage's findings; verify each, and base the verdict on these:"
    else
      re="$mine"
      echo "TO RECHECK - open findings from the last audit; verify each, and base the verdict on these:"
    fi
    rn=0; [ -n "$re" ] && rn="$(printf '%s\n' "$re" | wc -l | tr -d ' ')"
    [ -n "$re" ] && printf '%s\n' "$re" | sed 's/^- \[ \] /  /' | head -n 60
    [ "$rn" -gt 60 ] && echo "  ... +$((rn - 60)) more to recheck: list them all with findings.sh list open and recheck every one"
    if [ -n "$later" ]; then
      ln="$(printf '%s\n' "$later" | wc -l | tr -d ' ')"
      echo "LATER STAGES ($ln) - from the last audit, left for a later stage of fixing on purpose. Don't report them or count them in the verdict; if one is now fixed, list its ID under FIXED:"
      printf '%s\n' "$later" | sed 's/^- \[ \] /  /' | head -n 40
      [ "$ln" -gt 40 ] && echo "  ... +$((ln - 40)) more"
    fi
    rest="$(grep -aE '^- \[ \] ' "$F" | grep -avE -- " $t\$| found [0-9-]+\$")"
    [ $# -gt 0 ] && rest="$(printf '%s\n' "$rest" | while IFS= read -r l; do [ -n "$l" ] || continue; id="$(printf '%s' "$l" | cut -c7-11)"; case " $* " in (*" $id "*) ;; (*) printf '%s\n' "$l" ;; esac; done)"
    n=0; [ -n "$rest" ] && n="$(printf '%s\n' "$rest" | wc -l | tr -d ' ')"
    echo "OTHER OPEN FINDINGS ($n) - from earlier audits. Don't report them, and don't count them in the verdict; if one is now fixed, list its ID under FIXED:"
  else
    rest="$(grep -aE '^- \[ \] ' "$F")"
    n=0; [ -n "$rest" ] && n="$(printf '%s\n' "$rest" | wc -l | tr -d ' ')"
    echo "OPEN FINDINGS ($n) - already reported. Don't report them again; if one is now fixed, list its ID under FIXED:"
  fi
  [ -n "$rest" ] && printf '%s\n' "$rest" | sed 's/^- \[ \] /  /' | head -n 40
  [ "$n" -gt 40 ] && echo "  ... +$((n - 40)) more"
  echo "ACCEPTED ($a) - the owner chose to leave these. Never report them:"
  grep -aE '^- \[~\] ' "$F" | sed 's/^- \[~\] /  /' | head -n 40
  [ "$a" -gt 40 ] && echo "  ... +$((a - 40)) more"
  return 0
}

# The track record: what the audits caught and what happened to it. Counts only,
# no AI: a review with nothing found doesn't prove the code is free of bugs.
report() {
  L=.claude/audit-log.md
  name="$(basename "$ROOT")"
  if [ ! -f "$L" ] && [ ! -f "$F" ]; then echo "No audits recorded in $name yet."; return 0; fi
  echo "AUDIT TRACK RECORD - $name"
  if [ -f "$L" ]; then
    awk -F ' · ' '
      /<!-- audit / {
        n++; d = substr($1, 3, 10); if (first == "" || d < first) first = d; if (d > last) last = d
        v = $2; sm = $4
        if (v == "ACCEPT") acc++
        else if (v == "QUICK") q++
        else if (v == "UI" || sm ~ /^ui check/) ui++
        else if (sm ~ /^recheck:/) rc++
        else if (sm ~ /^full:/) { full++; if (d > lf) lf = d }
        else st++
      }
      END {
        if (n == 0) { print "Audits: none logged yet"; exit }
        print "Period: " first " to " last
        printf "Audits: %d (step %d, full %d, rechecks of fixes %d, UI checks %d, quick %d, skipped on purpose %d)\n", n, st, full, rc, ui, q, acc
        print "Last full audit: " (lf == "" ? "never" : lf)
      }' "$L"
  fi
  [ -f "$F" ] || { echo "Findings: none recorded"; return 0; }
  awk -F ' [|] ' '
    /^- \[[ x~]\] [0-9a-f]+ [|] / {
      t++; box = substr($1, 4, 1); sev = $2; k[$3]++; s[sev]++
      if (box == "x") { if ($0 ~ /[|] fixed [0-9-]+: undone/) u++; else fx++ }
      else if (box == "~") ac++
      else { op++; if (sev == "BLOCKER") ob++ }
    }
    END {
      if (t == 0) { print "Findings: none recorded"; exit }
      printf "Problems caught: %d (blockers %d, fixes %d, nits %d)\n", t, s["BLOCKER"] + 0, s["FIX"] + 0, s["NIT"] + 0
      printf "Fixed and confirmed by a separate check: %d of %d (%d%%)\n", fx, t, int(100 * fx / t + 0.5)
      if (u) printf "Gone because the change that caused them was undone: %d\n", u
      printf "Left on purpose by the owner: %d\n", ac + 0
      printf "Still open: %d (blockers %d)\n", op + 0, ob + 0
      m = 0; for (x in k) { kk[++m] = x }
      for (i = 1; i <= m; i++) for (j = i + 1; j <= m; j++) if (k[kk[j]] > k[kk[i]] || (k[kk[j]] == k[kk[i]] && kk[j] < kk[i])) { tmp = kk[i]; kk[i] = kk[j]; kk[j] = tmp }
      line = ""; for (i = 1; i <= m && i <= 3; i++) line = line (i > 1 ? ", " : "") kk[i] " (" k[kk[i]] ")"
      print "Caught most often: " line
    }' "$F"
  echo "Counts come from .claude/audit-log.md and .claude/audit-findings.md. An audit that finds nothing doesn't prove the code has no bugs."
}

kinds() {
  [ -f "$F" ] || { echo "No findings recorded yet."; return 0; }
  grep -aE "$LINE_RE" "$F" | awk -F ' [|] ' '{ print $3 }' | sort | uniq -c | sort -rn
}

repeats() {
  [ -n "${1:-}" ] || usage
  [ -f "$F" ] || { echo 0; return 0; }
  K="$1" awk -F ' [|] ' '/^- \[[ x~]\] / && $3 == ENVIRON["K"] { n++ } END { print n + 0 }' "$F"
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
dedupe   # folds duplicate lines a merge may have left, before any read or write
case "$cmd" in
  add) add ;;
  set) setst "$@" ;;
  retag) retag "$@" ;;
  carry) carry "$@" ;;
  sync) sync "$@" ;;
  list) list "$@" ;;
  count) count "$@" ;;
  brief) brief "$@" ;;
  report) report ;;
  kinds) kinds ;;
  repeats) repeats "$@" ;;
  *) usage ;;
esac
