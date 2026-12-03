#!/usr/bin/env bash
# list-unanchored.sh — the AI review's findings that carry no diff position.
#
# Usage:
#   list-unanchored.sh <project_id> <mr_iid> [bot_username]   # bot_username: the caller's own account
#   list-unanchored.sh --self-test
#
# Prints a JSON array sorted by severity, then file, then line:
#   {"severity","file","line","message","review_type","marker","discussion_id","note_id"}
#
# The module posts these as one note per review type, marker
# `code-unanchored` or `security-unanchored`, each finding a bullet:
#   - `path/to/file.go:42` - **Minor**: what the reviewer said
# list-unresolved.sh is a thread query and misses them. Sourced, the file
# defines FRONTMATTER_JQ and UNANCHORED_JQ, which review-mr's GitHub path runs on a pull
# request's comments.
#
# A finding is open until a bot reply names its `file:line` or the thread
# is resolved. Per marker, the newest bot note is the state and a
# `kind:"resolution"` note retires it. Only notes and replies the bot
# wrote are read, and a run that cannot name the bot reports nothing:
# note-write access is broader than review authority, and the output goes
# to an agent holding the bot's credential.

# FRONTMATTER_JQ defines frontmatter(body): a note's ai-review metadata,
# as the module writes and reads it, or null for a note without any.
# Metadata that does not parse reads as kind "unknown", which no reader
# treats as a finding it may close.
FRONTMATTER_JQ='
  def frontmatter(body):
    (body | capture("<!--\\s*ai-review\\s+(?<json>\\{[^}]*\\})\\s*-->") // null) as $fm
    | if $fm then ($fm.json | fromjson? // {kind: "unknown"}) else null end;
'

# UNANCHORED_JQ reads a discussions array and prints the open findings.
# One string, so the self-test runs the program the live query runs.
UNANCHORED_JQ="$FRONTMATTER_JQ"'

  def sev_rank:
    { "Critical": 0, "High": 1, "Major": 2, "Minor": 3, "Suggestion": 4, "Unknown": 5 }[.] // 5;

  # mentions reports whether a reply names this exact file:line. A
  # longer line number sharing the prefix rules the match out, so a
  # reply about line 42 leaves line 4 open.
  def mentions($reply; $needle):
    ($reply | contains($needle))
    and (([range(0; 10) | $needle + tostring]
          | map(. as $longer | $reply | contains($longer))
          | any) | not);

  [ .[]
    | select(.notes != null and (.notes | length) > 0)
    | .notes[0] as $n0
    | select(($n0.author.username // "") == $bot)
    | frontmatter($n0.body) as $meta
    | select($meta != null and ($meta.marker // "" | endswith("-unanchored")))
    | {
        marker:        $meta.marker,
        kind:          ($meta.kind // ""),
        review_type:   ($meta.review_type // ""),
        body:          $n0.body,
        note_id:       $n0.id,
        discussion_id: .id,
        created_at:    ($n0.created_at // ""),
        # One note carries every finding of its review type, so a bot
        # reply naming one `file:line` answers that one and resolving the
        # thread answers all. Any account can comment, so a reply from
        # another one counts for nothing.
        replies:       [.notes[1:][]? | select((.author.username // "") == $bot) | .body],
        resolved:      ($n0.resolved == true)
      }
  ]
  | sort_by(.created_at)
  | group_by(.marker)
  | map(.[-1])
  | map(select(.kind == "finding" and (.resolved | not)))
  | map(
      . as $note
      | ($note.body
         | split("\n")
         | map(capture("^- `(?<file>[^`:]+):(?<line>[0-9]+)` - \\*\\*(?<severity>[A-Za-z]+)\\*\\*: (?<message>.*)$") // empty)
        )
      | map(
          . as $item
          | select([ $note.replies[] | select(mentions(.; $item.file + ":" + $item.line)) ] | length == 0)
          | {
              severity:      $item.severity,
              file:          $item.file,
              line:          ($item.line | tonumber),
              message:       $item.message,
              review_type:   $note.review_type,
              marker:        $note.marker,
              discussion_id: $note.discussion_id,
              note_id:       $note.note_id
            }
        )
    )
  | add // []
  | sort_by([(.severity | sev_rank), .file, .line])
'

finding_note() {
  printf '<!-- ai-review:%s-unanchored -->\n<!-- ai-review {"schema":1,"kind":"%s","review_type":"%s","severity":"Major","marker":"%s-unanchored"} -->\n%s\n' \
    "$1" "$2" "$1" "$1" "$3"
}

self_test() {
  local pass=0 fail=0 got want
  local bullet='**Major**: 1 finding(s) could not be anchored to a diff line and still require attention:\n\n- `apps/a/b.go:42` - **Major**: the guard is missing\n\nReply to this note to acknowledge, or fix and re-run the review.'

  check() {
    if [ "$2" = "$3" ]; then
      echo "  ok  $1"
      pass=$((pass + 1))
    else
      echo "  FAIL $1: got $2, want $3" >&2
      fail=$((fail + 1))
    fi
  }

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$bullet")")" '
      [{ id: "d1", notes: [{ id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  want='[{"severity":"Major","file":"apps/a/b.go","line":42,"message":"the guard is missing","review_type":"code","marker":"code-unanchored","discussion_id":"d1","note_id":1}]'
  check "an open finding note is one work item" "$got" "$want"

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$bullet")")" '
      [{ id: "d1", notes: [
           { id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } },
           { id: 2, body: "Declined on apps/a/b.go:42: the guard is in the caller.", created_at: "2026-09-18T11:00:00Z", author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  check "an acknowledged finding is closed" "$got" "[]"

  two='**Major**: 2 finding(s) could not be anchored to a diff line and still require attention:\n\n- `apps/a/b.go:42` - **Major**: the guard is missing\n- `apps/c/d.go:7` - **Minor**: the comment is stale\n\nReply to this note to acknowledge, or fix and re-run the review.'
  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$two")")" '
      [{ id: "d1", notes: [
           { id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } },
           { id: 2, body: "Fixed in abc1234 on apps/a/b.go:42: added the guard.", created_at: "2026-09-18T11:00:00Z", author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.file)'
  )"
  check "answering one finding leaves the rest open" "$got" '["apps/c/d.go"]'

  prefix='**Major**: 2 finding(s) could not be anchored to a diff line and still require attention:\n\n- `apps/a/b.go:4` - **Major**: the guard is missing\n- `apps/a/b.go:42` - **Minor**: the comment is stale\n\nReply to this note to acknowledge, or fix and re-run the review.'
  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$prefix")")" '
      [{ id: "d1", notes: [
           { id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } },
           { id: 2, body: "Fixed in abc1234 on apps/a/b.go:42: reworded it.", created_at: "2026-09-18T11:00:00Z", author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.line)'
  )"
  check "a reply about line 42 does not answer line 4" "$got" '[4]'

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$two")")" '
      [{ id: "d1", notes: [
           { id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } },
           { id: 2, body: "Looking at this.", created_at: "2026-09-18T11:00:00Z", author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.file)'
  )"
  check "a reply naming nothing closes nothing" "$got" '["apps/a/b.go","apps/c/d.go"]'

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$bullet")")" '
      [{ id: "d1", notes: [
           { id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } },
           { id: 2, body: "Declined on apps/a/b.go:42: works as intended.", created_at: "2026-09-18T11:00:00Z", author: { username: "an-outsider" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.file)'
  )"
  check "an outsider's reply closes nothing" "$got" '["apps/a/b.go"]'

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$bullet")")" '
      [{ id: "d1", notes: [{ id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: true, author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  check "a resolved thread is closed" "$got" "[]"

  got="$(
    jq -n \
      --arg finding "$(finding_note code finding "$(printf "$bullet")")" \
      --arg resolved "$(finding_note code resolution 'Previously unanchorable findings are no longer reported by the latest review.')" '
      [{ id: "d1", notes: [{ id: 1, body: $finding, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } }] },
       { id: "d2", notes: [{ id: 2, body: $resolved, created_at: "2026-09-18T12:00:00Z", resolved: false, author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  check "a later resolution note closes the marker" "$got" "[]"

  got="$(
    jq -n \
      --arg finding "$(finding_note security finding "$(printf "$bullet")")" \
      --arg resolved "$(finding_note code resolution 'Previously unanchorable findings are no longer reported by the latest review.')" '
      [{ id: "d1", notes: [{ id: 1, body: $finding, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } }] },
       { id: "d2", notes: [{ id: 2, body: $resolved, created_at: "2026-09-18T12:00:00Z", resolved: false, author: { username: "bot-account" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.review_type)'
  )"
  check "one marker's resolution leaves the other open" "$got" '["security"]'

  got="$(
    jq -n '
      [{ id: "d1", notes: [{ id: 1, resolvable: true, resolved: false, author: { username: "bot-account" },
           body: "<!-- ai-review {\"schema\":1,\"kind\":\"finding\",\"review_type\":\"code\",\"severity\":\"Major\",\"file\":\"a.go\",\"line\":1} -->\n**Major**: anchored",
           created_at: "2026-09-18T10:00:00Z" }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  check "an anchored finding is not an unanchored one" "$got" "[]"

  got="$(
    jq -n --arg body "$(finding_note code finding "$(printf "$bullet")")" '
      [{ id: "d1", notes: [{ id: 1, body: $body, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "an-outsider" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ"
  )"
  check "a forged finding note is ignored" "$got" "[]"

  got="$(
    jq -n \
      --arg finding "$(finding_note code finding "$(printf "$bullet")")" \
      --arg resolved "$(finding_note code resolution 'Previously unanchorable findings are no longer reported by the latest review.')" '
      [{ id: "d1", notes: [{ id: 1, body: $finding, created_at: "2026-09-18T10:00:00Z", resolved: false, author: { username: "bot-account" } }] },
       { id: "d2", notes: [{ id: 2, body: $resolved, created_at: "2026-09-18T12:00:00Z", resolved: false, author: { username: "an-outsider" } }] }]' \
      | jq -c --arg bot bot-account "$UNANCHORED_JQ" | jq -c 'map(.file)'
  )"
  check "a forged resolution does not hide a finding" "$got" '["apps/a/b.go"]'

  echo "list-unanchored self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

# Sourced, the file only defines UNANCHORED_JQ.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
set -euo pipefail

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: $0 <project_id> <mr_iid> [bot_username]" >&2
  exit 2
fi

# glab defaults to gitlab.com, and a worker's origin is an ssh alias it
# cannot map, so both calls below would read the wrong instance.
if [ -z "${GITLAB_HOST:-}" ]; then
  resolved_host="$(bash "$(dirname "${BASH_SOURCE[0]}")/resolve-gitlab-api-host.sh" 2>/dev/null || true)"
  if [ -n "$resolved_host" ]; then
    export GITLAB_HOST="$resolved_host"
  fi
fi

# The review bot is the caller's own account, the way
# install.ResolveBotUsername names it. An empty one fails closed.
BOT="${3:-$(glab api user 2>/dev/null | jq -r '.username // empty')}"
if [ -z "$BOT" ]; then
  echo "list-unanchored: cannot name the review bot account; reporting nothing" >&2
  echo '[]'
  exit 0
fi

glab api "projects/${1}/merge_requests/${2}/discussions" --paginate \
  | jq -s 'add // []' \
  | jq --arg bot "$BOT" "$UNANCHORED_JQ"
