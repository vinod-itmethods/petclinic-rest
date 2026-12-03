#!/usr/bin/env bash
# github-pr-state.sh — the open review work on one GitHub pull request,
# read through the repository's Reign Gateway route.
#
# Usage:
#   github-pr-state.sh <pull request URL>
#   github-pr-state.sh --self-test
#
# Prints one JSON object:
#   pr          {number, title, state, body, source_branch, target_branch,
#                head_sha, same_repository, web_url}
#   threads     the open review threads, oldest first:
#               {discussion_id, file, line, author, meta, body, replies:[{author, body}]}
#               meta is the head comment's ai-review frontmatter, or null
#               for a human's thread
#   unanchored  the open findings the review could not anchor, in the
#               list-unanchored.sh shape; discussion_id is issuecomment-<id>
#   ci          github-ci-status.sh's result for the source branch
#
# GitHub's REST API cannot resolve a review thread, so a resolution is a
# reply carrying `kind:"resolution"` frontmatter, as in ai-review's GitHub
# surface. A thread is open until the automation account, or the thread's
# own author, posts one after the head comment's last edit. An unanchored
# finding is open until a later comment from the automation account links
# its note and names its `file:line`; only notes the automation account
# wrote are read.
#
# Required environment, which the worker runtime stamps:
#   REIGN_CODE_HOST_REPOSITORY   the repository behind the route (owner/name)
#   REIGN_CODE_HOST_BOT_USERNAME the automation account
# plus the route and credential github-gateway.sh reads. Exits 1 with the
# reason on stderr when any read fails.

set -uo pipefail

state_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
review_ai_scripts="$state_dir/../../review-ai/scripts"
missing() {
  echo "github-pr-state: the review-ai scripts are missing beside $state_dir" >&2
  exit 1
}
# shellcheck source=../../review-ai/scripts/github-ci-status.sh
. "$review_ai_scripts/github-ci-status.sh" || missing
# shellcheck source=../../review-ai/scripts/list-unanchored.sh
. "$review_ai_scripts/list-unanchored.sh" || missing

# THREADS_JQ reads the review comments and prints the open threads. GitHub
# sets in_reply_to_id of every reply to the thread's first comment, and
# logins compare without case, as GitHub's do. $bot is lowercase.
THREADS_JQ="$FRONTMATTER_JQ"'
  def login: .user.login | ascii_downcase;
  (map(select((.in_reply_to_id // 0) != 0)) | group_by(.in_reply_to_id)
   | map({key: (.[0].in_reply_to_id | tostring), value: .}) | from_entries) as $replies_to
  | [ .[] | select((.in_reply_to_id // 0) == 0)
      | . as $head
      | frontmatter($head.body) as $meta
      | select($meta == null or ($meta.kind | IN("summary", "resolution", "reply") | not))
      | ($replies_to[$head.id | tostring] // []) as $replies
      | select(any($replies[];
          (login == $bot or login == ($head | login))
          and (frontmatter(.body) // {}).kind == "resolution"
          and .created_at >= $head.updated_at) | not)
      | {
          discussion_id: ($head.id | tostring),
          file: $head.path,
          line: ($head.line // $head.original_line),
          author: $head.user.login,
          meta: $meta,
          body: $head.body,
          replies: [ $replies[] | {author: .user.login, body} ]
        } ]
'

# UNANCHORED_GITHUB_JQ shapes the issue comments as the discussions
# UNANCHORED_JQ reads, then runs it. A pull request comment has no thread,
# so a reply links the note it answers (github-pr-reply.sh writes the
# link). Each unanchored note the automation account wrote gets as replies
# the later comments it wrote that link that note and carry no ai-review
# metadata; another review's note on the same file:line answers nothing.
# $bot is lowercase.
UNANCHORED_GITHUB_JQ="$FRONTMATTER_JQ"'
  def bot: (.user.login | ascii_downcase) == $bot;
  def note: {id, body, created_at, resolved: false, author: {username: $bot}};
  [ .[] | select(bot and frontmatter(.body) == null) ] as $plain
  | [ .[] | select(bot and ((frontmatter(.body) // {}).marker // "" | endswith("-unanchored")))
      | . as $c
      | ("#issuecomment-" + ($c.id | tostring) + "(?![0-9])") as $link
      | {id: ("issuecomment-" + ($c.id | tostring)),
         notes: ([$c | note] + [ $plain[] | select(.id > $c.id and (.body | test($link))) | note ])} ]
  | '"$UNANCHORED_JQ"

# pr_state URL prints the result object.
pr_state() {
  route_pr_url "$1" || {
    echo "github-pr-state: want a pull request URL of ${REIGN_CODE_HOST_REPOSITORY:-the routed repository}, like https://github.com/owner/repo/pull/42, got: $1" >&2
    return 2
  }
  [ -n "${REIGN_CODE_HOST_BOT_USERNAME:-}" ] || {
    echo "github-pr-state: no REIGN_CODE_HOST_BOT_USERNAME, so no comment can be trusted as the review's" >&2
    return 1
  }
  local bot dir status=0 base="/repos/$REIGN_CODE_HOST_REPOSITORY/issues/$PR_NUMBER"
  bot="$(printf '%s' "$REIGN_CODE_HOST_BOT_USERNAME" | tr '[:upper:]' '[:lower:]')"
  # A busy pull request's comments outgrow an argument, so they go through
  # files.
  dir="$(mktemp -d)" || return 1
  if ! gateway_request GET "/repos/$REIGN_CODE_HOST_REPOSITORY/pulls/$PR_NUMBER" >"$dir/pr"; then
    echo "github-pr-state: cannot read $REPOSITORY#$PR_NUMBER through the Gateway route" >&2
    status=1
  elif ! gateway_list "/repos/$REIGN_CODE_HOST_REPOSITORY/pulls/$PR_NUMBER/comments" >"$dir/comments" ||
    ! gateway_list "$base/comments" >"$dir/notes"; then
    echo "github-pr-state: cannot read the comments of $REPOSITORY#$PR_NUMBER" >&2
    status=1
  elif ! ci_status "$(jq -r '.head.ref' "$dir/pr")" >"$dir/ci" ||
    ! jq --arg bot "$bot" "$THREADS_JQ" "$dir/comments" >"$dir/threads" ||
    ! jq --arg bot "$bot" "$UNANCHORED_GITHUB_JQ" "$dir/notes" >"$dir/unanchored"; then
    status=1
  else
    jq -n --slurpfile pr "$dir/pr" --slurpfile ci "$dir/ci" --slurpfile threads "$dir/threads" --slurpfile unanchored "$dir/unanchored" '
      $pr[0] as $pr
      | {
          pr: {
            number: $pr.number, title: $pr.title, state: $pr.state, body: ($pr.body // ""),
            source_branch: $pr.head.ref, target_branch: $pr.base.ref, head_sha: $pr.head.sha,
            same_repository: ($pr.head.repo.id != null and $pr.head.repo.id == $pr.base.repo.id),
            web_url: $pr.html_url
          },
          threads: $threads[0],
          unanchored: $unanchored[0],
          ci: $ci[0]
        }' || status=1
  fi
  rm -rf "$dir"
  return "$status"
}

self_test() {
  local got pass=0 fail=0 bot='reign-factory[bot]'

  check() {
    if [ "$2" = "$3" ]; then
      echo "  ok  $1"
      pass=$((pass + 1))
    else
      echo "  FAIL $1: got $2, want $3" >&2
      fail=$((fail + 1))
    fi
  }

  threads() {
    jq --arg bot "$bot" "$THREADS_JQ" | jq -c 'map(.discussion_id)'
  }

  local finding='<!-- ai-review {"schema":1,"kind":"finding","review_type":"code","severity":"Major","file":"a.go","line":3} -->\n**Major**: the guard is missing'
  local resolution='<!-- ai-review {"schema":1,"kind":"resolution"} -->\nFixed in abc1234: added the guard.'
  head() {
    jq -cn --argjson id "$1" --arg body "$(printf "$2")" --arg login "$3" --arg updated "${4:-2026-10-21T10:00:00Z}" \
      '{id: $id, path: "a.go", line: 3, body: $body, user: {login: $login}, created_at: "2026-10-21T10:00:00Z", updated_at: $updated}'
  }
  reply() {
    jq -cn --argjson id "$1" --argjson to "$2" --arg body "$(printf "$3")" --arg login "$4" \
      '{id: $id, in_reply_to_id: $to, body: $body, user: {login: $login}, created_at: "2026-10-21T11:00:00Z"}'
  }

  got="$(printf '[%s]' "$(head 1 "$finding" "$bot")" | threads)"
  check "an AI finding with no reply is open" "$got" '["1"]'
  got="$(printf '[%s,%s]' "$(head 1 "$finding" "$bot")" "$(reply 2 1 "$resolution" "$bot")" | threads)"
  check "the automation account's resolution reply closes it" "$got" '[]'
  got="$(printf '[%s,%s]' "$(head 1 "$finding" "$bot")" "$(reply 2 1 'Declined: the guard is in the caller.' "$bot")" | threads)"
  check "a declining reply leaves it open" "$got" '["1"]'
  got="$(printf '[%s,%s]' "$(head 1 "$finding" "$bot")" "$(reply 2 1 "$resolution" mallory)" | threads)"
  check "someone else's resolution closes nothing" "$got" '["1"]'
  got="$(printf '[%s,%s]' "$(head 1 "$finding" "$bot" 2026-10-21T12:00:00Z)" "$(reply 2 1 "$resolution" "$bot")" | threads)"
  check "a resolution older than the head's last edit closes nothing" "$got" '["1"]'
  got="$(printf '[%s,%s]' "$(head 1 'Why not a map here?' alice)" "$(reply 2 1 "$resolution" "$bot")" | threads)"
  check "a human's thread closes on the automation account's resolution" "$got" '[]'
  got="$(printf '[%s,%s]' "$(head 1 "$finding" "$bot")" "$(reply 2 1 "$resolution" 'Reign-Factory[bot]')" | threads)"
  check "logins compare without case" "$got" '[]'
  got="$(printf '[%s]' "$(head 1 '<!-- ai-review {"schema":1,"kind":"summary"} -->\nsummary' "$bot")" | threads)"
  check "a summary is not a thread" "$got" '[]'

  # Unanchored findings: the newest finding note per marker, less the items
  # a later plain comment from the automation account names.
  local note='<!-- ai-review:code-unanchored -->\n<!-- ai-review {"schema":1,"kind":"finding","review_type":"code","severity":"Major","marker":"code-unanchored"} -->\n**Major**: 2 finding(s) could not be anchored to a diff line and still require attention:\n\n- `a.go:4` - **Major**: the guard is missing\n- `b.go:7` - **Minor**: the comment is stale\n'
  local other='<!-- ai-review:security-unanchored -->\n<!-- ai-review {"schema":1,"kind":"finding","review_type":"security","severity":"Major","marker":"security-unanchored"} -->\n**Major**: 1 finding(s) could not be anchored to a diff line and still require attention:\n\n- `a.go:4` - **Major**: the input is not validated\n'
  comment() {
    jq -cn --argjson id "$1" --arg body "$(printf "$2")" --arg login "$3" \
      '{id: $id, body: $body, user: {login: $login}, created_at: "2026-10-21T1\($id):00:00Z"}'
  }
  unanchored() {
    jq -c --arg bot "$bot" "$UNANCHORED_GITHUB_JQ" | jq -c 'map("\(.review_type) \(.file):\(.line) \(.discussion_id)")'
  }

  got="$(printf '[%s]' "$(comment 1 "$note" "$bot")" | unanchored)"
  check "an unanchored note lists its findings" "$got" '["code a.go:4 issuecomment-1","code b.go:7 issuecomment-1"]'
  local re1='Re: https://github.com/acme/widgets/pull/4#issuecomment-1\n\n'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 "${re1}Fixed in abc1234 on a.go:4: added the guard." "$bot")" | unanchored)"
  check "a later reply linking the note and naming file:line answers that finding" "$got" '["code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 'Fixed in abc1234 on a.go:4: added the guard.' "$bot")" | unanchored)"
  check "a reply that links no note answers nothing" "$got" '["code a.go:4 issuecomment-1","code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 "$other" "$bot")" "$(comment 3 "${re1}Fixed in abc1234 on a.go:4: initialized the map." "$bot")" | unanchored)"
  check "answering one review's finding leaves another review's finding on the same line open" "$got" \
    '["security a.go:4 issuecomment-2","code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 "Re: #issuecomment-12\n\nFixed on a.go:4." "$bot")" | unanchored)"
  check "a link to a longer comment id answers nothing" "$got" '["code a.go:4 issuecomment-1","code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 "${re1}Fixed on a.go:4 and b.go:7." mallory)" | unanchored)"
  check "someone else's reply answers nothing" "$got" '["code a.go:4 issuecomment-1","code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" "$bot")" "$(comment 2 "$other" "$bot")" | unanchored)"
  check "another review's note naming the same line answers nothing" "$got" \
    '["code a.go:4 issuecomment-1","security a.go:4 issuecomment-2","code b.go:7 issuecomment-1"]'
  got="$(printf '[%s,%s]' "$(comment 1 "$note" mallory)" "$(comment 2 'nothing' "$bot")" | unanchored)"
  check "a note the automation account did not write is ignored" "$got" '[]'

  # pr_state reads the pull request, both comment lists and the source
  # branch's CI through the route, and joins them.
  local finding_comment reply_comment note_comment
  finding_comment="$(head 11 "$finding" "$bot")"
  reply_comment="$(reply 12 11 'Declined: the guard is in the caller.' "$bot")"
  note_comment="$(comment 1 "$note" "$bot")"
  gateway_request() {
    printf '%s %s\n' "$1" "$2" >>"$REQUESTS"
    case "$2" in
    */pulls/4) echo '{"number":4,"title":"t","state":"open","body":null,"html_url":"https://github.com/acme/widgets/pull/4",
      "head":{"ref":"reign/eng-7","sha":"abc","repo":{"id":9}},"base":{"ref":"main","repo":{"id":9}}}' ;;
    */pulls/4/comments\?*page=1) printf '[%s,%s]' "$finding_comment" "$reply_comment" ;;
    */issues/4/comments\?*page=1) printf '[%s]' "$note_comment" ;;
    */check-runs) echo '{"check_runs":[]}' ;;
    */status) echo '{"state":"pending","statuses":[]}' ;;
    *) echo '[]' ;;
    esac
  }
  REQUESTS="$(mktemp)"
  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets REIGN_CODE_HOST_BOT_USERNAME="$bot" pr_state https://github.com/Acme/Widgets/pull/4 |
    jq -c '[.pr.source_branch, .pr.head_sha, .pr.same_repository, (.threads | map(.discussion_id)), (.threads[0].replies | length), (.unanchored | length), .ci.state]')"
  check "pr_state joins the pull request, its threads, its notes and CI" "$got" '["reign/eng-7","abc",true,["11"],1,2,"none"]'
  check "pr_state reads only the repository's own paths" "$(grep -cv ' /repos/acme/widgets/' "$REQUESTS")" "0"
  rm -f "$REQUESTS"

  # pr_state refuses a pull request of another repository before any call.
  gateway_request() {
    echo "called" >&2
    return 1
  }
  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets REIGN_CODE_HOST_BOT_USERNAME="$bot" pr_state https://github.com/acme/other/pull/4 2>&1)"
  check "another repository's pull request is refused unread" "$got" \
    "github-pr-state: want a pull request URL of acme/widgets, like https://github.com/owner/repo/pull/42, got: https://github.com/acme/other/pull/4"
  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets pr_state https://github.com/acme/widgets/pull/4 2>/dev/null; echo "rc=$?")"
  check "no automation account reads nothing" "$got" "rc=1"

  echo "github-pr-state self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
  --self-test)
    self_test
    exit $?
    ;;
  "")
    echo "usage: github-pr-state.sh <pull request URL> | --self-test" >&2
    exit 2
    ;;
  *) pr_state "$1" ;;
  esac
fi
