#!/usr/bin/env bash
# Reconcile a clean local branch with an immutable, fetched remote commit.
# Exit 2: observed lease mismatch. Exit 3: local/remote divergence. Exit 1: other error.
set -euo pipefail
fail() { echo "$2" >&2; exit "$1"; }
[ "$#" -eq 4 ] || fail 1 'usage: prepare-branch.sh --check|--apply branch fetched-sha expected-sha'
mode=$1 branch=$2 fetched=$3 expected=$4
case "$mode" in --check|--apply) ;; *) fail 1 'unknown preparation mode' ;; esac
case "$branch" in main|master) fail 1 'refusing to rewrite a default branch' ;; esac
default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD || true)
[ "$branch" != "${default#origin/}" ] || fail 1 'refusing to rewrite a default branch'
git check-ref-format --branch "$branch" >/dev/null || fail 1 'invalid branch name'
for sha in "$fetched" "$expected"; do
  [[ "$sha" =~ ^[0-9a-f]{40}$ || "$sha" =~ ^[0-9a-f]{64}$ ]] || fail 1 'full commit SHA required'
done
[ "$fetched" = "$expected" ] || fail 2 "observed head differs from fetched head for $branch"
git cat-file -e "$fetched^{commit}" || fail 1 'fetched commit is unavailable'
git diff --quiet && git diff --cached --quiet || fail 1 'tracked changes present'
for state_dir in rebase-merge rebase-apply; do
  [ ! -d "$(git rev-parse --git-path "$state_dir")" ] || fail 1 'rebase already in progress'
done
[ ! -f "$(git rev-parse --git-path MERGE_HEAD)" ] || fail 1 'merge already in progress'
git symbolic-ref -q HEAD >/dev/null || fail 1 'detached HEAD'
ref="refs/heads/$branch"
if git show-ref --verify --quiet "$ref"; then
  local_head=$(git rev-parse "$ref")
  if [ "$local_head" = "$fetched" ]; then
    state=equal
  elif git merge-base --is-ancestor "$local_head" "$fetched"; then
    state=behind
  elif git merge-base --is-ancestor "$fetched" "$local_head"; then
    state=ahead
  else
    fail 3 "local and fetched histories diverge for $branch"
  fi
else
  state=missing
fi
printf 'BRANCH_STATE: branch=%s state=%s\n' "$branch" "$state"
[ "$mode" = --apply ] || exit 0
if [ "$state" = missing ]; then
  git checkout -b "$branch" "$fetched" || fail 1 'cannot create branch from fetched head'
else
  git checkout "$branch" || fail 1 'cannot check out branch'
  if [ "$state" = behind ]; then
    git merge --ff-only "$fetched" || fail 1 'cannot fast-forward local branch'
  fi
fi
# Before the rebase, the local input must contain the fetched history.
git merge-base --is-ancestor "$fetched" HEAD || fail 1 'prepared branch omits fetched history'
