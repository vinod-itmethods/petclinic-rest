#!/usr/bin/env bash
# usage: prepare-branch-review.sh [<branch>]
#
# Prepares a branch-mode review for review-ai and prints shell assignments
# for REVIEW_REF, REVIEW_SOURCE, and REVIEW_DIFF. With a branch it resolves
# one commit, adds a detached worktree at it, and writes the diff from
# main. With no argument it writes the diff of the current branch and adds
# no worktree. Exit 2: the branch does not resolve. Exit 3: the diff is
# empty, and the script already removed what it made. Runs on macOS bash
# 3.2 and on Linux, and needs only git and mktemp.
set -euo pipefail

tmp="${TMPDIR:-/tmp}"
tmp="${tmp%/}"
branch="${1:-}"

if [ -z "$branch" ]; then
  diff_file="$(mktemp "$tmp/ai-review-diff-XXXXXXXX")"
  if ! git diff main...HEAD >"$diff_file"; then
    rm -f "$diff_file"
    echo "prepare-branch-review: git diff main...HEAD failed" >&2
    exit 1
  fi
  if [ ! -s "$diff_file" ]; then
    rm -f "$diff_file"
    echo "prepare-branch-review: no changes to review between main and HEAD" >&2
    exit 3
  fi
  printf 'REVIEW_DIFF=%q\n' "$diff_file"
  exit 0
fi

# A failed fetch is fine: a local branch still resolves. The explicit
# refspec creates origin/<branch> on a single-branch clone too.
git fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/$branch" >/dev/null 2>&1 || true

ref="$(git rev-parse --verify --quiet "origin/$branch^{commit}")" ||
  ref="$(git rev-parse --verify --quiet "$branch^{commit}")" || {
  echo "prepare-branch-review: branch $branch does not exist on origin or locally" >&2
  exit 2
}

source_dir="$(mktemp -d "$tmp/ai-review-src-XXXXXXXX")"
if ! git worktree add --detach "$source_dir" "$ref" >&2; then
  rm -rf "$source_dir"
  echo "prepare-branch-review: cannot add a worktree at $ref" >&2
  exit 1
fi

diff_file="$(mktemp "$tmp/ai-review-diff-XXXXXXXX")"
cleanup() {
  git worktree remove --force "$source_dir" >&2 || true
  rm -f "$diff_file"
}
if ! git diff "main...$ref" >"$diff_file"; then
  cleanup
  echo "prepare-branch-review: git diff main...$ref failed" >&2
  exit 1
fi
if [ ! -s "$diff_file" ]; then
  cleanup
  echo "prepare-branch-review: no changes to review between main and $branch" >&2
  exit 3
fi

printf 'REVIEW_REF=%q\n' "$ref"
printf 'REVIEW_SOURCE=%q\n' "$source_dir"
printf 'REVIEW_DIFF=%q\n' "$diff_file"
