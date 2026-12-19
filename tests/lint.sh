#!/usr/bin/env bash
# Syntax check plus a guard against features missing from macOS's bash 3.2.
set -u
cd "$(dirname "$0")/.." || exit 1
rc=0
for f in src/*.mjs; do node --check "$f" || { echo "syntax error: $f"; rc=1; }; done
for f in src/*.sh dist/*.sh tests/*.sh; do
  bash -n "$f" || { echo "syntax error: $f"; rc=1; }
done
BASH4='declare -A|mapfile|readarray|local -n|declare -n|coproc|;;&|&>>|\|&|\$\{[A-Za-z_]+(,,|\^\^|,|\^)\}|\$\{[A-Za-z_]+@[QEPAa]\}|printf -v [A-Za-z_]+ .*%\(|\$EPOCHSECONDS|\$EPOCHREALTIME|\bwait -n\b'
if grep -nE "$BASH4" src/*.sh dist/*.sh; then
  echo "bash 4+ feature found above - macOS ships bash 3.2"; rc=1
fi
# awk's NR == FNR treats every line as the first file when that file is empty.
if grep -nE 'NR *== *FNR|FNR *== *NR' src/*.sh; then echo "use FILENAME == ARGV[1] instead of NR == FNR (empty first file)"; rc=1; fi
# bash 3.2 misreads a case pattern's ")" inside $( ... ) as the end of the substitution:
# write such patterns with a leading "(", as in: case $x in (a) ...
if grep -nE '\$\(.*case .* in [^(]' src/*.sh; then
  echo "case inside \$( ) needs (pattern) for bash 3.2"; rc=1
fi
[ "$rc" -eq 0 ] && echo "lint ok"
exit "$rc"
