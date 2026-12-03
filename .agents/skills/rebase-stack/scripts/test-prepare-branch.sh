#!/usr/bin/env bash
# Boundary tests: real git, isolated local remotes, no network or user hooks.
set -euo pipefail
helper="$(cd "$(dirname "$0")" && pwd)/prepare-branch.sh"
[ -f "$helper" ] || { echo 'FAIL: branch preparation helper missing' >&2; exit 1; }
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME='Branch test' GIT_AUTHOR_EMAIL='test@example.invalid'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
new_case() {
  local case_dir="$test_root/$1"
  mkdir -p "$case_dir"
  git init -q --bare "$case_dir/remote"
  git init -q -b main "$case_dir/work"
  cd "$case_dir/work"
  git remote add origin "$case_dir/remote"
  echo base > base
  git add base
  git commit -qm base
  git push -q origin main
  git checkout -qb "$branch"
  echo feature > feature
  git add feature
  git commit -qm feature
  git push -q -u origin "$branch"
  initial=$(git rev-parse HEAD)
  git clone -q -b "$branch" "$case_dir/remote" "$case_dir/other"
  other="$case_dir/other"
}
remote_commit() {
  echo remote > "$other/remote-work"
  git -C "$other" add remote-work
  git -C "$other" commit -qm remote
  git -C "$other" push -q origin "$branch"
}
local_commit() {
  echo local > local-work
  git add local-work
  git commit -qm local
}
prepare() { bash "$helper" "$1" "$branch" "$fetched" "$expected"; }
expect_refused() {
  local code=0
  prepare --apply >"$test_root/error" 2>&1 || code=$?
  [ "$code" -eq "$1" ] || { cat "$test_root/error"; echo "unexpected exit $code"; exit 1; }
}
for branch in ca/start ca/child; do
  tag=${branch#ca/}
  new_case "$tag-behind"
  remote_commit
  git fetch -q origin
  fetched=$(git rev-parse "origin/$branch"); expected=$fetched
  prepare --check
  [ "$(git rev-parse HEAD)" = "$initial" ]
  prepare --apply
  [ "$(git rev-parse HEAD)" = "$fetched" ]
  git rebase origin/main >/dev/null
  git push -q --force-with-lease="refs/heads/$branch:$expected" origin "$branch"
  [ "$(git --git-dir=../remote rev-parse "refs/heads/$branch")" = "$fetched" ]
  [ -f remote-work ]

  new_case "$tag-ahead"
  local_commit
  local_head=$(git rev-parse HEAD)
  fetched=$(git rev-parse "origin/$branch"); expected=$fetched
  prepare --apply
  [ "$(git rev-parse HEAD)" = "$local_head" ]
  git push -q --force-with-lease="refs/heads/$branch:$expected" origin "$branch"
  [ -f local-work ]

  new_case "$tag-diverged"
  local_commit
  local_head=$(git rev-parse HEAD)
  remote_commit
  git fetch -q origin
  fetched=$(git rev-parse "origin/$branch"); expected=$fetched
  expect_refused 3
  [ "$(git rev-parse HEAD)" = "$local_head" ]
  [ "$(git --git-dir=../remote rev-parse "refs/heads/$branch")" = "$fetched" ]

  new_case "$tag-missing"
  fetched=$initial; expected=$fetched
  git checkout -q main
  git branch -D "$branch" >/dev/null
  prepare --apply
  [ "$(git rev-parse HEAD)" = "$fetched" ]

  new_case "$tag-concurrent"
  fetched=$initial; expected=$fetched
  prepare --apply
  remote_commit
  if git push --force-with-lease="refs/heads/$branch:$expected" origin "$branch" >"$test_root/push" 2>&1; then
    echo 'FAIL: concurrent remote push was overwritten'; exit 1
  fi
  [ "$(git --git-dir=../remote rev-parse "refs/heads/$branch")" = "$(git -C "$other" rev-parse HEAD)" ]
  [ "$(git rev-parse HEAD)" = "$initial" ]
done
branch=ca/start
new_case stale-observed-head
remote_commit
git fetch -q origin
fetched=$(git rev-parse "origin/$branch"); expected=$initial
expect_refused 2
[ "$(git rev-parse HEAD)" = "$initial" ]
new_case dirty
fetched=$initial; expected=$initial
echo dirty >> feature
expect_refused 1
grep -q dirty feature
new_case untracked-obstruction
remote_commit
git fetch -q origin
fetched=$(git rev-parse "origin/$branch"); expected=$fetched
echo preserve > remote-work
expect_refused 1
grep -q preserve remote-work
[ "$(git rev-parse HEAD)" = "$initial" ]
new_case remote-default
git remote set-head origin "$branch"
fetched=$initial; expected=$initial
expect_refused 1
grep -q 'default branch' "$test_root/error"
echo 'PASS: stale, ahead, diverged, missing, concurrent, observed-head, dirty, untracked and default-branch cases'
