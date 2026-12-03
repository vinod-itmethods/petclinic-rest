#!/usr/bin/env bash
# github-pr-reply.sh — answer one review thread or unanchored finding on a
# GitHub pull request, through the repository's Reign Gateway route.
#
# Usage:
#   github-pr-reply.sh <pull request URL> <discussion_id> <body file> [--resolve]
#   github-pr-reply.sh --self-test
#
# discussion_id comes from github-pr-state.sh:
#   <comment id>           a review thread: the reply joins the thread
#   issuecomment-<id>      an unanchored finding: the reply is a new pull
#                          request comment that links that note, and must
#                          name the finding's file:line to answer it
#
# --resolve marks a thread's reply as its resolution with
# `kind:"resolution"` frontmatter, which is how a thread resolves on
# GitHub's REST API (see github-pr-state.sh). It applies to threads only.
# The pull request must be of REIGN_CODE_HOST_REPOSITORY, and the route and
# the credential are those github-gateway.sh reads; the run grant admits
# replies only on the pull request it assigns.

set -uo pipefail

# shellcheck source=../../review-ai/scripts/github-gateway.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../review-ai/scripts/github-gateway.sh" || {
  echo "github-pr-reply: github-gateway.sh is missing" >&2
  exit 1
}

# RESOLUTION_FRONTMATTER is the ai-review note metadata of a resolution.
RESOLUTION_FRONTMATTER='<!-- ai-review {"schema":1,"kind":"resolution"} -->'

# pr_reply URL DISCUSSION_ID BODY_FILE [--resolve] posts the reply.
pr_reply() {
  local url="$1" discussion="$2" body_file="$3" resolve="${4:-}" path request
  route_pr_url "$url" || {
    echo "github-pr-reply: want a pull request URL of ${REIGN_CODE_HOST_REPOSITORY:-the routed repository}, got: $url" >&2
    return 2
  }
  [ -r "$body_file" ] || {
    echo "github-pr-reply: cannot read $body_file" >&2
    return 2
  }
  if [[ "$discussion" =~ ^[1-9][0-9]*$ ]] && { [ -z "$resolve" ] || [ "$resolve" = --resolve ]; }; then
    path="/repos/$REPOSITORY/pulls/$PR_NUMBER/comments/$discussion/replies"
  elif [[ "$discussion" =~ ^issuecomment-[1-9][0-9]*$ ]] && [ -z "$resolve" ]; then
    path="/repos/$REPOSITORY/issues/$PR_NUMBER/comments"
  else
    echo "github-pr-reply: '$discussion $resolve' is neither a review thread nor an unanchored finding's comment, which has no thread to resolve" >&2
    return 2
  fi

  # A thread reply's resolution carries the frontmatter; an unanchored
  # finding's reply links the note it answers, which has no thread.
  local prefix=""
  if [ -n "$resolve" ]; then
    prefix="$RESOLUTION_FRONTMATTER"$'\n'
  elif [[ "$discussion" == issuecomment-* ]]; then
    prefix="Re: https://github.com/$REPOSITORY/pull/$PR_NUMBER#$discussion"$'\n\n'
  fi
  request="$(mktemp)" || return 1
  jq -n --arg prefix "$prefix" --rawfile body "$body_file" '{body: ($prefix + $body)}' >"$request"
  gateway_request POST "$path" "$request" >/dev/null
  local status=$?
  rm -f "$request"
  [ "$status" -eq 0 ] || echo "github-pr-reply: the reply to $discussion answered HTTP $GATEWAY_STATUS" >&2
  return "$status"
}

self_test() {
  local tmp got pass=0 fail=0 url=https://github.com/acme/widgets/pull/4
  local REIGN_CODE_HOST_REPOSITORY=acme/widgets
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

  gateway_request() {
    printf '%s %s\n' "$1" "$2" >"$tmp/request"
    cp "$3" "$tmp/sent"
    GATEWAY_STATUS=201
  }
  printf 'Fixed in abc1234: added the guard.' >"$tmp/body"

  pr_reply "$url" 11 "$tmp/body" --resolve
  check "a thread reply goes to the thread" "$(cat "$tmp/request")" "POST /repos/acme/widgets/pulls/4/comments/11/replies"
  check "--resolve prefixes the resolution frontmatter" "$(jq -r .body "$tmp/sent")" \
    "$(printf '%s\nFixed in abc1234: added the guard.' "$RESOLUTION_FRONTMATTER")"

  pr_reply "$url" 11 "$tmp/body"
  check "a plain reply carries the body alone" "$(jq -r .body "$tmp/sent")" "Fixed in abc1234: added the guard."

  pr_reply "$url" issuecomment-7 "$tmp/body"
  check "an unanchored finding's reply is a pull request comment" "$(cat "$tmp/request")" "POST /repos/acme/widgets/issues/4/comments"
  check "it links the note it answers" "$(jq -r .body "$tmp/sent")" \
    "$(printf 'Re: https://github.com/acme/widgets/pull/4#issuecomment-7\n\nFixed in abc1234: added the guard.')"

  : >"$tmp/request"
  for got in "issuecomment-7 --resolve" "issuecomment-x" "11/../12" "PR_kwDO" "0" "11 --force"; do
    # shellcheck disable=SC2086 # the case carries its own flag.
    if pr_reply "$url" $got "$tmp/body" 2>/dev/null; then
      check "$got is refused" sent refused
    fi
  done
  check "a malformed discussion is never sent" "$(cat "$tmp/request")" ""
  if pr_reply https://github.com/acme/other/pull/4 11 "$tmp/body" 2>/dev/null; then
    check "another repository's pull request is refused" sent refused
  fi

  echo "github-pr-reply self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
  --self-test)
    self_test
    exit $?
    ;;
  esac
  [ "$#" -ge 3 ] && [ "$#" -le 4 ] || {
    echo "usage: github-pr-reply.sh <pull request URL> <discussion_id> <body file> [--resolve]" >&2
    exit 2
  }
  pr_reply "$@"
fi
