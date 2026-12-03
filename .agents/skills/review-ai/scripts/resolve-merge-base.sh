#!/usr/bin/env bash
# resolve-merge-base.sh — the commit a worker's affected set diffs against.
#
# Usage:
#   resolve-merge-base.sh [target_branch]   # default: main
#   resolve-merge-base.sh --self-test
#
# Creates the `origin/<target>` tracking ref a shallow single-branch clone
# lacks, deepens until the merge base resolves, and prints it. No common
# ancestor within the bound exits 1 with the reason on stderr.
#
#   BASE=$(bash resolve-merge-base.sh main)
#   nx show projects --affected --base="$BASE" --head=HEAD

set -euo pipefail

DEEPEN_STEPS="${MERGE_BASE_DEEPEN_STEPS:-8}"
DEEPEN_DEPTH="${MERGE_BASE_DEEPEN_DEPTH:-200}"

resolve_merge_base() {
  local target="$1" refspec configured_refspec step=0 base
  local -a deepen_refspecs
  refspec="+refs/heads/$target:refs/remotes/origin/$target"
  deepen_refspecs=("$refspec")
  # Deepen the cloned source branch too; HEAD may contain unpushed commits.
  while IFS= read -r configured_refspec; do
    [ -z "$configured_refspec" ] || deepen_refspecs+=("$configured_refspec")
  done < <(git config --get-all remote.origin.fetch || true)

  if ! git fetch --quiet origin "$refspec" >/dev/null 2>&1; then
    echo "resolve-merge-base: cannot fetch origin/$target; a stale ref would gate the wrong base" >&2
    return 1
  fi

  while :; do
    base="$(git merge-base "origin/$target" HEAD 2>/dev/null || true)"
    if [ -n "$base" ]; then
      printf '%s\n' "$base"
      return 0
    fi

    [ "$step" -lt "$DEEPEN_STEPS" ] || break
    step=$((step + 1))

    [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = "true" ] || break
    git fetch --quiet --deepen="$DEEPEN_DEPTH" origin "${deepen_refspecs[@]}" >/dev/null 2>&1 ||
      git fetch --quiet --unshallow origin "${deepen_refspecs[@]}" >/dev/null 2>&1 ||
      break
  done

  echo "resolve-merge-base: no common ancestor of origin/$target and HEAD" >&2
  return 1
}

# self_test clones a depth-1 single-branch repository and resolves in it.
self_test() {
  local origin clone want got pass=0 fail=0
  SELF_TEST_DIR="$(mktemp -d)"
  trap 'rm -rf "$SELF_TEST_DIR"' EXIT
  origin="$SELF_TEST_DIR/origin"
  clone="$SELF_TEST_DIR/clone"

  git init --quiet --initial-branch=main "$origin"
  git -C "$origin" config user.email t@example.com
  git -C "$origin" config user.name t
  echo one >"$origin/a"
  git -C "$origin" add a
  git -C "$origin" commit --quiet -m one
  want="$(git -C "$origin" rev-parse HEAD)"
  git -C "$origin" checkout --quiet -b feature
  echo two >"$origin/b"
  git -C "$origin" add b
  git -C "$origin" commit --quiet -m two
  echo three >"$origin/a"
  git -C "$origin" commit --quiet -am three

  git clone --quiet --depth=1 --single-branch --branch feature "file://$origin" "$clone"

  got="$(cd "$clone" && resolve_merge_base main || echo FAILED)"
  if [ "$got" = "$want" ]; then
    echo "  ok  a shallow single-branch clone resolves the merge base"
    pass=$((pass + 1))
  else
    echo "  FAIL shallow clone: got $got, want $want" >&2
    fail=$((fail + 1))
  fi

  if (cd "$clone" && resolve_merge_base no-such-branch >/dev/null 2>&1); then
    echo "  FAIL an unknown target branch must not answer" >&2
    fail=$((fail + 1))
  else
    echo "  ok  an unknown target branch fails loudly"
    pass=$((pass + 1))
  fi

  echo "resolve-merge-base self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

resolve_merge_base "${1:-main}"
