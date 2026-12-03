#!/usr/bin/env bash
# open-pr.sh — open the pull request for the current branch on a GitHub
# repository, through the repository's Reign Gateway route.
#
# Usage:
#   open-pr.sh --title <title> --body-file <file> [--base <branch>] [--draft]
#   open-pr.sh --self-test
#
# Prints one JSON line: {"number":42,"url":"https://github.com/...","created":true}.
# "created" is false when the branch already had an open pull request into
# the base. The script looks for one first, because once the supervisor
# records it the run grant refuses another create. A create that GitHub
# refuses with 422 because one appeared meanwhile is looked up again. Exits
# 1 with the reason on stderr otherwise.
#
# The head is the current branch, which the worker has pushed. The base is
# --base, else REIGN_FACTORY_HARNESS_BASE_BRANCH, else
# REIGN_FACTORY_HARNESS_TARGET_BRANCH. The repository is
# REIGN_CODE_HOST_REPOSITORY (owner/name); the route and the credential are
# those github-gateway.sh reads. A run grant admits the create only from the
# run's own branch into its target, and only while its change is pending;
# it admits the lookup at any time.

set -uo pipefail

land_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../review-ai/scripts/github-gateway.sh
. "$land_script_dir/../../review-ai/scripts/github-gateway.sh" || {
  echo "open-pr: github-gateway.sh is missing" >&2
  exit 1
}

# pr_line CREATED prints the result line from a pull request object, and
# fails on anything else.
pr_line() {
  jq -ce --argjson created "$1" 'select(type == "object" and .number != null) | {number, url: .html_url, created: $created}'
}

# open_pr TITLE BODY_FILE BASE DRAFT opens the pull request, or finds the
# open one GitHub reports for the branch.
open_pr() {
  local title="$1" body_file="$2" base="$3" draft="$4" head dir status
  head="$(git branch --show-current)"
  [ -n "$head" ] || {
    echo "open-pr: not on a branch" >&2
    return 1
  }
  dir="$(mktemp -d)" || return 1
  jq -n --arg title "$title" --rawfile body "$body_file" --arg head "$head" --arg base "$base" --argjson draft "$draft" \
    '{title: $title, body: $body, head: $head, base: $base, draft: $draft}' >"$dir/request" &&
    open_or_find "$dir" "$head" "$base"
  status=$?
  rm -rf "$dir"
  return "$status"
}

# find_open HEAD BASE prints the result line of the open pull request from
# HEAD into BASE, and fails when there is none.
find_open() {
  gateway_request GET "/repos/$REIGN_CODE_HOST_REPOSITORY/pulls?head=${REIGN_CODE_HOST_REPOSITORY%%/*}:$1&base=$2&state=open" |
    jq --arg head "$1" --arg base "$2" 'first(.[]? | select(.head.ref == $head and .base.ref == $base))' | pr_line false
}

# open_or_find DIR HEAD BASE returns the open pull request from HEAD into
# BASE, or posts DIR/request to open it.
open_or_find() {
  find_open "$2" "$3" && return
  # Not in a command substitution, so GATEWAY_STATUS reaches this shell.
  if gateway_request POST "/repos/$REIGN_CODE_HOST_REPOSITORY/pulls" "$1/request" >"$1/answer"; then
    pr_line true <"$1/answer"
    return
  fi
  [ "$GATEWAY_STATUS" = 422 ] && find_open "$2" "$3" || {
    echo "open-pr: creating the pull request answered HTTP $GATEWAY_STATUS, and none is open from $2 into $3: $(cat "$1/answer")" >&2
    return 1
  }
}

main() {
  local title="" body_file="" base="" draft=false
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --title) title="${2:-}"; shift ;;
    --body-file) body_file="${2:-}"; shift ;;
    --base) base="${2:-}"; shift ;;
    --draft) draft=true ;;
    *)
      echo "usage: open-pr.sh --title <title> --body-file <file> [--base <branch>] [--draft]" >&2
      return 2
      ;;
    esac
    shift
  done
  base="${base:-${REIGN_FACTORY_HARNESS_BASE_BRANCH:-${REIGN_FACTORY_HARNESS_TARGET_BRANCH:-}}}"
  [ -n "$title" ] && [ -r "$body_file" ] && [ -n "$base" ] || {
    echo "open-pr: a title, a readable body file and a base branch are required" >&2
    return 2
  }
  [ -n "${REIGN_CODE_HOST_REPOSITORY:-}" ] || {
    echo "open-pr: no REIGN_CODE_HOST_REPOSITORY; a GitHub pull request opens only through the Gateway route" >&2
    return 1
  }
  open_pr "$title" "$body_file" "$base" "$draft"
}

self_test() {
  local tmp got pass=0 fail=0
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  check() {
    if [ "$2" = "$3" ]; then
      echo "  ok  $1"
      pass=$((pass + 1))
    else
      echo "  FAIL $1: got $2, want $3" >&2
      fail=$((fail + 1))
    fi
  }

  git init -q -b reign/eng-7 "$tmp/repo" || return 1
  printf 'Closes ENG-7\n' >"$tmp/body.md"

  # The fake gateway_request answers a lookup with OPEN_PRS, and a second
  # one with OPEN_PRS_LATER; a create with CREATE_STATUS. It records every
  # request and the body it was sent.
  gateway_request() {
    printf '%s %s\n' "$1" "$2" >>"$tmp/requests"
    if [ "$1" = POST ]; then
      cp "$3" "$tmp/sent"
      GATEWAY_STATUS="$CREATE_STATUS"
      if [ "$CREATE_STATUS" = 201 ]; then
        echo '{"number":42,"html_url":"https://github.com/acme/widgets/pull/42"}'
        return 0
      fi
      echo '{"message":"Validation Failed","errors":[{"message":"A pull request already exists for acme:reign/eng-7."}]}'
      return 1
    fi
    GATEWAY_STATUS=200
    if [ "$(grep -c '^GET' "$tmp/requests")" -gt 1 ]; then echo "${OPEN_PRS_LATER:-[]}"; else echo "${OPEN_PRS:-[]}"; fi
  }

  run() {
    (cd "$tmp/repo" && REIGN_CODE_HOST_REPOSITORY=acme/widgets REIGN_FACTORY_HARNESS_BASE_BRANCH=main main "$@")
  }

  local open41='[{"number":41,"html_url":"https://github.com/acme/widgets/pull/41","head":{"ref":"reign/eng-7"},"base":{"ref":"main"}}]'
  local other='[{"number":40,"html_url":"https://github.com/acme/widgets/pull/40","head":{"ref":"reign/eng-7"},"base":{"ref":"release"}}]'

  : >"$tmp/requests"
  got="$(CREATE_STATUS=201 run --title "ENG-7: fix" --body-file "$tmp/body.md")"
  check "a new branch opens its pull request" "$got" '{"number":42,"url":"https://github.com/acme/widgets/pull/42","created":true}'
  check "the create carries the run's branch and target" "$(jq -c '{title, body, head, base, draft}' "$tmp/sent")" \
    '{"title":"ENG-7: fix","body":"Closes ENG-7\n","head":"reign/eng-7","base":"main","draft":false}'
  check "it looks by head and base, then creates" "$(tr '\n' ';' <"$tmp/requests")" \
    "GET /repos/acme/widgets/pulls?head=acme:reign/eng-7&base=main&state=open;POST /repos/acme/widgets/pulls;"

  : >"$tmp/requests"
  got="$(OPEN_PRS="$open41" CREATE_STATUS=403 run --title t --body-file "$tmp/body.md")"
  check "an open pull request is returned without a create" "$got" '{"number":41,"url":"https://github.com/acme/widgets/pull/41","created":false}'
  check "no create is sent for it" "$(grep -c '^POST' "$tmp/requests")" "0"

  : >"$tmp/requests"
  got="$(OPEN_PRS_LATER="$open41" CREATE_STATUS=422 run --title t --body-file "$tmp/body.md")"
  check "a 422 finds the pull request that appeared meanwhile" "$got" '{"number":41,"url":"https://github.com/acme/widgets/pull/41","created":false}'

  : >"$tmp/requests"
  got="$(OPEN_PRS="$other" OPEN_PRS_LATER="$other" CREATE_STATUS=422 run --title t --body-file "$tmp/body.md" 2>/dev/null; echo "rc=$?")"
  check "a pull request into another base is not this one" "$got" "rc=1"

  : >"$tmp/requests"
  got="$(CREATE_STATUS=403 run --title t --body-file "$tmp/body.md" 2>/dev/null; echo "rc=$?")"
  check "a refusal with nothing open fails" "$got" "rc=1"

  : >"$tmp/requests"
  CREATE_STATUS=201 run --title t --body-file "$tmp/body.md" --base release --draft >/dev/null
  check "--base and --draft reach the create" "$(jq -c '[.base, .draft]' "$tmp/sent")" '["release",true]'

  got="$(cd "$tmp/repo" && unset REIGN_CODE_HOST_REPOSITORY && REIGN_FACTORY_HARNESS_BASE_BRANCH=main main --title t --body-file "$tmp/body.md" 2>/dev/null; echo "rc=$?")"
  check "no repository makes no call" "$got" "rc=1"

  echo "open-pr self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  if [ "${1:-}" = --self-test ]; then
    self_test
    exit $?
  fi
  main "$@"
fi
