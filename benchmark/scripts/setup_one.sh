#!/usr/bin/env bash
# setup_one.sh <index> <fork-pr-url>  -> <bench>/repos/prNN at the PR head; prints base and head
set -u
i="$1"; url="$2"; repo="${url%/pull/*}"; d="<bench>/repos/pr$i"
rm -rf "$d"; git clone -q --filter=blob:none --no-checkout "$repo.git" "$d" || { echo "pr$i CLONE_FAIL"; exit 1; }
cd "$d" || exit 1
git fetch -q origin "+refs/pull/1/head:refs/bench/head" "+refs/pull/1/merge:refs/bench/merge" 2>/dev/null || git fetch -q origin "+refs/pull/1/head:refs/bench/head"
head="$(git rev-parse refs/bench/head)"
if git rev-parse -q --verify refs/bench/merge >/dev/null; then
  tip="$(git rev-parse refs/bench/merge^1)"
else
  tip="$(git rev-parse origin/HEAD 2>/dev/null || git rev-parse "$(git symbolic-ref refs/remotes/origin/HEAD)")"
fi
base="$(git merge-base "$tip" "$head")"
git -c advice.detachedHead=false checkout -q "$head" || { echo "pr$i CHECKOUT_FAIL"; exit 1; }
echo "pr$i $base $head $(git diff --shortstat "$base" "$head")"
