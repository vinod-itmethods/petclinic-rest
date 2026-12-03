#!/usr/bin/env bash
# usage: review-mr.sh <MR_IID>
#
# Runs one MR-mode AI review with the ai-review binary and prints the
# REVIEW_RESULT line on every exit path. This is the whole of review-ai
# Phase 3 and Phase 4 for MR mode: the agent runs this command unchanged
# and forwards the last line.
#
# The script resolves what it needs and never asks a question, so it runs
# the same on a laptop, on a Coder box, and inside a worker Job that has
# no operator attached.
#
# Optional inputs, each one skipping the step that derives it:
#   GITLAB_API_HOST        API host, e.g. gitlab.itmethods.com
#   PROJECT_ID             numeric GitLab project id
#   TARGET_BRANCH          MR target branch
#   BASE_SHA HEAD_SHA      MR diff refs; BASE_SHA is the preferred diff
#                          base once the object database holds it, and a
#                          shallow clone is deepened until it or the
#                          merge base resolves
#   GITLAB_AI_REVIEW_TOKEN API token; otherwise read from the glab login
#   REVIEW_RUN_DIR         where the diff, the MR-head worktree and the log go
#   AI_REVIEW_PROVIDER     claude or codex; otherwise the worker's agent
#   AI_REVIEW_MODEL        (REIGN_FACTORY_HARNESS_AI_*) or the credential on the
#                          machine decides, as ai-review-provider.sh says
#
# The AI CLI ai-review runs reads its own credential: for Codex
# CODEX_API_KEY, CODEX_ACCESS_TOKEN, or ${CODEX_HOME:-$HOME/.codex}/auth.json,
# and for Claude CLAUDE_CODE_OAUTH_TOKEN or ANTHROPIC_API_KEY.
#
# Run: bash .agents/skills/review-ai/scripts/review-mr.sh 1819
# Self-test: add --self-test.

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# fail prints the reason, then the contract line the harness reads, and
# stops. Every early exit goes through it so the worker log always
# carries one REVIEW_RESULT line.
#
# It exits 0. The supervisor reads a
# non-zero exit as a crashed worker: it preserves the deterministic MR
# workspace for forensics, the next tick's Acquire answers AlreadyHeld,
# and the MR strands. A handled failure is the `REVIEW_RESULT: error=`
# line plus a clean exit, which releases the workspace and bumps the
# bounded review-failures ladder. See onMRWorkerExit in
# apps/reign-factory/supervisor/supervisor/dispatch_mr_exit.go.
fail() {
  echo "review-mr: $2" >&2
  # The run log holds the command output behind the reason. Print its
  # tail so a worker transcript carries the evidence, not just the label.
  if [ -n "${LOG:-}" ] && [ -s "${LOG:-}" ]; then
    echo "review-mr: last lines of $LOG" >&2
    tail -10 "$LOG" >&2
  fi
  echo "REVIEW_RESULT: error=$1"
  exit 0
}

# The exclude list and the provider resolution each live in one file that
# the branch-mode targets read too. The trusted bootstrap copies both
# beside this script.
# shellcheck source=ai-review-flags.sh
. "$script_dir/ai-review-flags.sh" 2>/dev/null ||
  fail ai_review_flags_missing "no ai-review-flags.sh beside $script_dir/review-mr.sh"
# shellcheck source=ai-review-provider.sh
. "$script_dir/ai-review-provider.sh" 2>/dev/null ||
  fail ai_review_provider_missing "no ai-review-provider.sh beside $script_dir/review-mr.sh"
# shellcheck source=review-prompt.sh
. "$script_dir/review-prompt.sh" 2>/dev/null ||
  fail review_prompt_missing "no review-prompt.sh beside $script_dir/review-mr.sh"

# glab_api calls the API against the resolved host with the token the run
# resolved. A worker Pod's remote is an ssh alias that glab cannot map to
# an instance, so `projects/:id` and a bare call both fail there. Naming
# the host and the project keeps one form working everywhere.
#
# glab reads GITLAB_TOKEN and knows nothing of GITLAB_AI_REVIEW_TOKEN, so
# a run given only the review token would otherwise fail this preflight
# while ai-review went on to accept the same value. The assignment is local
# to the call, so the token reaches no argv and no exported environment.
glab_api() {
  GITLAB_TOKEN="$GITLAB_AI_REVIEW_TOKEN" glab api --hostname "$GITLAB_API_HOST" "$@"
}

# project_path reads the group/project out of the origin remote, in every
# spelling git accepts: ssh://host/path, host:path, and https://host/path.
project_path() {
  local remote
  remote="$(git config --get remote.origin.url)" || return 1
  [ -n "$remote" ] || return 1
  remote="${remote%.git}"
  remote="${remote#*://}"
  remote="${remote#*@}"
  # What is left is host<separator>path. The separator is ':' for the
  # scp-like form and '/' for a URL, and an optional port sits between.
  printf '%s\n' "$remote" | sed -E 's#^[^/:]+(:[0-9]+)?[:/]##'
}

# MERGE_BASE_DEEPEN_STEPS bounds the search. A worker clones the
# workspace shallow, so the first fetch of the target branch can land
# short of the commit the MR branch was cut from, and `origin/<target>`
# and HEAD then have no common ancestor at all. Deepening is the only way
# to find one, and a bound keeps a genuinely unrelated history from
# pulling the whole repository.
MERGE_BASE_DEEPEN_STEPS=5
MERGE_BASE_DEEPEN_DEPTH=250

# have_commit reports whether the object database holds a commit.
have_commit() {
  [ -n "${1:-}" ] && [ "$1" != "null" ] && git cat-file -e "$1^{commit}" 2>/dev/null
}

# target_refspec names the remote-tracking ref the diff reads. A worker
# clones one branch, so the clone's own refspec covers the MR branch
# alone and a plain `git fetch origin <target>` updates FETCH_HEAD
# without ever creating `origin/<target>`. Spelling the refspec out makes
# the tracking ref exist on a single-branch clone and on a full one.
target_refspec() {
  printf '+refs/heads/%s:refs/remotes/origin/%s\n' "$TARGET_BRANCH" "$TARGET_BRANCH"
}

# mr_head_refspec names the read-only ref GitLab keeps for an MR's head.
# The workspace is not it: a worker checks out the lease branch its
# dispatch named, which on a Kubernetes worker is cut from the target.
mr_head_refspec() {
  printf '+refs/merge-requests/%s/head:refs/remotes/origin/mr-%s\n' "$1" "$1"
}

# fetch_mr_head brings the MR head into the local repository and prints
# the sha. 1 is an unfetchable ref, 2 a head that is not the one the API
# named, which means the MR moved under the run.
fetch_mr_head() {
  local iid="$1" want="$2" got
  git fetch origin "$(mr_head_refspec "$iid")" >>"$LOG" 2>&1 || return 1
  got="$(git rev-parse "refs/remotes/origin/mr-$iid" 2>>"$LOG")" || return 1
  if [ "$got" != "$want" ]; then
    echo "review-mr: !$iid moved: the API named $want, the ref carries $got" >&2
    return 2
  fi

  printf '%s\n' "$got"
}

# deepen_history extends a shallow clone by one step and reports whether
# it grew. The last step converts the clone outright, because a repository
# whose remaining history is shorter than one deepen step never reports
# progress otherwise.
deepen_history() {
  [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = "true" ] || return 1
  # Both sides of the merge base have to grow: the target branch, and
  # the MR head once the run knows the iid.
  local specs=("$(target_refspec)")
  if [ -n "${MR_IID:-}" ]; then
    specs+=("$(mr_head_refspec "$MR_IID")")
  fi
  git fetch --deepen="$MERGE_BASE_DEEPEN_DEPTH" origin "${specs[@]}" >>"$LOG" 2>&1 ||
    git fetch --unshallow origin "${specs[@]}" >>"$LOG" 2>&1 ||
    return 1
  return 0
}

# resolve_diff_base prints the commit the review diff starts from, for
# the head it is given.
#
# GitLab's own diff_refs.base_sha comes first, because that is the base
# the MR page shows and the one the posted comments anchor against. It is
# used only once the object database actually holds it. Otherwise the
# merge base of the target branch and the head answers, and a shallow
# clone is deepened in bounded steps until one of the two resolves.
resolve_diff_base() {
  local head="$1" step=0 base
  while :; do
    if have_commit "${BASE_SHA:-}"; then
      printf '%s\n' "$BASE_SHA"
      return 0
    fi
    base="$(git merge-base "origin/$TARGET_BRANCH" "$head" 2>>"$LOG")"
    if [ -n "$base" ]; then
      printf '%s\n' "$base"
      return 0
    fi
    [ "$step" -lt "$MERGE_BASE_DEEPEN_STEPS" ] || return 1
    step=$((step + 1))
    deepen_history || return 1
  done
}

# source_tree prints the directory the review exports. The workspace
# answers when it already stands on the MR head; otherwise a detached
# worktree at that sha does, so the tree, the diff and --head-sha are one
# revision.
source_tree() {
  local head="$1" dir
  if [ "$(git rev-parse HEAD 2>/dev/null)" = "$head" ]; then
    printf '.\n'
    return 0
  fi

  dir="$RUN_DIR/mr-head"
  git worktree prune >>"$LOG" 2>&1
  rm -rf "$dir"
  git worktree add --detach "$dir" "$head" >>"$LOG" 2>&1 || return 1

  printf '%s\n' "$dir"
}

# encode_path turns group/project into the form the projects endpoint
# takes as an id.
encode_path() {
  printf '%s\n' "${1//\//%2F}"
}

# read_gitlab_token prints the API token and nothing else. It never
# echoes the value anywhere a log or a process listing could hold it.
#
# A worker Pod mounts the bot token read-only and names the file in
# REIGN_WORKER_GITLAB_TOKEN_FILE. The harness feeds that same token to
# `glab auth login`, but `glab config get token` does not read it back
# on every glab build, so the mount is the reliable source there. A
# laptop and a Coder box have the glab login and no mount.
read_gitlab_token() {
  local file="${REIGN_WORKER_GITLAB_TOKEN_FILE:-}" token=""

  if [ -n "$file" ] && [ -r "$file" ]; then
    token="$(tr -d '[:space:]' <"$file")"
    [ -n "$token" ] && {
      printf '%s\n' "$token"
      return 0
    }
  fi

  token="$(glab config get token --host "$GITLAB_API_HOST" 2>/dev/null | tr -d '[:space:]')"
  [ -n "$token" ] && {
    printf '%s\n' "$token"
    return 0
  }

  token="$(glab auth status --hostname "$GITLAB_API_HOST" -t 2>&1 |
    sed -nE 's/.*[Tt]oken: ([A-Za-z0-9_-]+).*/\1/p' | head -1)"
  [ -n "$token" ] && {
    printf '%s\n' "$token"
    return 0
  }

  return 1
}

# reconcile_held_label keeps the printed REVIEW_RESULT and the applied
# approval labels from contradicting each other. ai-review decides each
# axis separately and prints one result line for both, so an all-zero
# line can arrive with a label held. The supervisor corroborates the line
# against the labels and would record a failed review for a correct one,
# so a held label on a non-blocking line is reported as unknown=1, the
# count both sides treat as fail-closed.
reconcile_held_label() {
  local result="$1" log="$2"

  grep -aq 'Label held:' "$log" || { printf '%s\n' "$result"; return 0; }

  local blocking
  blocking="$(
    printf '%s\n' "$result" \
      | tr ' ' '\n' \
      | awk -F= '
          $1 == "critical" || $1 == "high" || $1 == "major" || $1 == "unknown" { n += $2 }
          $1 == "minor" && $2 >= 2 { n += $2 }
          END { print n + 0 }'
  )"
  [ "$blocking" -eq 0 ] || { printf '%s\n' "$result"; return 0; }

  echo "review-mr: ai-review held an approval label on an all-zero result; reporting unknown=1" >&2
  printf '%s\n' "$result" | sed -E 's/(^|[[:space:]])unknown=[0-9]+/\1unknown=1/'
}

# review_provider resolves the provider and the model of the run, or stops
# it with the reason. ai-review-provider.sh holds the order.
review_provider() {
  resolve_ai_review_provider ||
    fail "${AI_REVIEW_RESOLVE_ERROR:-ai_review_provider_unknown}" "cannot pick the ai-review provider; see the line above"
  resolve_ai_review_sandbox
}

# review_prompt_file KIND SOURCE_DIR DIFF_FILE writes .ai-review/KIND-review.md
# with the repository's toolchain facts in front of it into the run
# directory and prints that path. When the render fails it prints the raw
# prompt path, so the review still runs.
review_prompt_file() {
  local raw=".ai-review/$1-review.md" out="${RUN_DIR:-$(dirname "$LOG")}/$1-review.md"
  if render_review_prompt "$raw" "$3" "$2" >"$out" 2>>"$LOG"; then
    printf '%s\n' "$out"
  else
    echo "review-mr: could not add the toolchain facts to $raw; using it as is" >>"$LOG"
    printf '%s\n' "$raw"
  fi
}

# Credential values stay on stdin, never in argv or the posted payload.
review_diagnostic_secrets() {
  {
    jq -n '[env | to_entries[] |
      select(.key | test("token|secret|password|api.?key|authorization"; "i")) |
      .value | select(length > 0)]' || return 1
    local file
    for file in "${CODEX_HOME:-$HOME/.codex}/auth.json" \
      "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" "${REIGN_WORKER_GITLAB_TOKEN_FILE:-}"; do
      [ -e "$file" ] || continue
      [ -r "$file" ] || return 1
      jq -Rsc '. as $raw |
        try (fromjson | [.. | strings | select(length > 0)])
        catch [$raw | gsub("^\\s+|\\s+$"; "") | select(length > 0)]' <"$file" || return 1
    done
  } | jq -cs 'flatten | unique | sort_by(length) | reverse'
}

# Provider text stays inside indented code to prevent GitLab quick actions.
# Redact before truncating to avoid partial credentials in the note.
review_failure_diagnostic() {
  local secrets
  secrets="$(review_diagnostic_secrets)" || return 1
  {
    printf '%s\n' "$secrets"
    cat "$LOG"
  } | jq -Rnr '
    (input | fromjson) as $secrets |
    [inputs] | join("\n") |
    reduce $secrets[] as $secret (.;
      split($secret) | join("[REDACTED]")) |
    gsub("(?i)bearer\\s+[^\\s\"\\x27,;]+"; "Bearer [REDACTED]") |
    gsub("(?i)(?:[a-z0-9_]*(?:token|secret|password|api[_-]?key|authorization)[a-z0-9_]*[\"\\x27]?\\s*[:=]\\s*)[^\\r\\n,;}]+";
      "[REDACTED CREDENTIAL]") |
    gsub("(?i)https?://[^\\s<>\"\\x27]+"; "[REDACTED URL]") |
    gsub("(?:sk-|glpat-|ghp_|gho_|eyJ)[A-Za-z0-9_.-]+"; "[REDACTED]") |
    gsub("[\u0000-\u0008\u000b-\u001f\u007f]"; "") |
    split("\n") | .[-20:] | join("\n") |
    .[:2000] | split("\n") | map("    " + .) | join("\n")
  '
}

post_review_failure() {
  local mr_iid="$1" diagnostic body
  [ -s "$LOG" ] && [ -n "${PROJECT_ID:-}" ] || return 0
  diagnostic="$(review_failure_diagnostic)" || {
    echo "review-mr: could not sanitize failure diagnostic; no note posted" >&2
    return 0
  }
  body="$(printf 'AI review failed (review execution failure).\n\nSanitized final output (up to 20 lines, 2000 characters):\n\n%s' "$diagnostic")"
  if ! printf '%s' "$body" | jq -Rs '{body: .}' |
    glab_api -X POST "projects/$PROJECT_ID/merge_requests/$mr_iid/notes" \
      -H 'Content-Type: application/json' --input - >/dev/null 2>&1; then
    echo "review-mr: could not post failure diagnostic; see the worker log" >&2
  fi
}

# run_ai_review SOURCE_DIR DIFF_FILE MR_IID runs both reviews with the
# ai-review binary and prints the reconciled REVIEW_RESULT line. The binary
# posts to the MR itself. Its Code and Security lines and its diagnostics go
# to the log and to stderr, so stdout carries the one contract line.
run_ai_review() {
  review_provider
  local code_prompt security_prompt
  code_prompt="$(review_prompt_file code "$1" "$2")"
  security_prompt="$(review_prompt_file security "$1" "$2")"
  ai-review review-all \
    "${AI_REVIEW_PROVIDER_ARGS[@]}" \
    "${AI_REVIEW_FLAGS[@]}" \
    --source "$1" \
    --code-prompt-file "$code_prompt" \
    --security-prompt-file "$security_prompt" \
    --diff "$2" \
    --gitlab-url "https://${GITLAB_API_HOST}/api/v4" \
    --project-id "${PROJECT_ID:-}" --mr-iid "$3" \
    --base-sha "${BASE_SHA:-}" --head-sha "${HEAD_SHA:-}" </dev/null 2>>"$LOG" | tee -a "$LOG" >&2
  local status="${PIPESTATUS[0]}"

  local result
  result="$(grep -a '^REVIEW_RESULT:' "$LOG" | tail -1)"
  if [ -n "$result" ]; then
    case "$result" in
      *error=*) post_review_failure "$3" ;;
    esac
    reconcile_held_label "$result" "$LOG"
    return 0
  fi

  if [ "$status" -ne 0 ]; then
    post_review_failure "$3"
    fail review_failed "ai-review exited $status; see $LOG"
  fi
  post_review_failure "$3"
  fail no_review_result "ai-review exited 0 with no REVIEW_RESULT line; see $LOG"
}

# require_tools stops the run before any GitLab call when a tool it runs
# is missing from PATH.
require_tools() {
  command -v ai-review >/dev/null 2>&1 ||
    fail ai_review_missing "no ai-review on PATH; run forge setup (installs it from tools/gotools)"
  command -v glab >/dev/null 2>&1 || fail glab_missing "no glab on PATH"
  command -v jq >/dev/null 2>&1 || fail jq_missing "no jq on PATH"
}

run_review() {
  local mr_iid="$1"

  local root
  root="$(git rev-parse --show-toplevel 2>/dev/null)"
  [ -n "$root" ] || fail not_a_repo "not inside a git worktree"
  cd "$root" || fail not_a_repo "cannot enter $root"

  # A supervisor-dispatched review worker's workspace is a checkout of
  # the MR head, which the MR author wrote, and the Pod mounts the bot
  # GitLab token and the codex credential beside it. Running this file
  # from that checkout would execute author-supplied code with those
  # credentials. The skill materializes the scripts from the default
  # branch into a directory outside the workspace and runs them there,
  # so refuse the workspace copy. A laptop and a Coder box set no worker
  # token mount and keep running from the repo.
  if [ -n "${REIGN_WORKER_GITLAB_TOKEN_FILE:-}" ]; then
    case "$script_dir/" in
    "$root"/*)
      fail review_script_untrusted \
        "refusing to run from the reviewed workspace $root; materialize the scripts from the default branch first"
      ;;
    esac
  fi

  require_tools

  # The provider resolves before any GitLab call, so a machine with no AI
  # credential stops here rather than after the fetches. run_ai_review
  # resolves again from the same inputs and gets the same answer.
  review_provider
  echo "review-mr: provider=$AI_REVIEW_RESOLVED_PROVIDER model=${AI_REVIEW_RESOLVED_MODEL:-ai-review default} ($AI_REVIEW_RESOLVED_SOURCE)" >&2

  # A run directory per run. A fixed /tmp name collides when a Coder host
  # carries several workers.
  RUN_DIR="${REVIEW_RUN_DIR:-$(mktemp -d)}"
  mkdir -p "$RUN_DIR" || fail run_dir_unwritable "cannot create $RUN_DIR"
  LOG="$RUN_DIR/review.log"
  : >"$LOG"

  if [ -z "${GITLAB_API_HOST:-}" ]; then
    # One host, first line only: a candidate list or a stray warning in
    # this value reaches `glab --hostname` as one unusable argument.
    GITLAB_API_HOST="$(bash "$script_dir/resolve-gitlab-api-host.sh" 2>>"$LOG" |
      head -1 | tr -d '[:space:]')" ||
      fail gitlab_api_host_unresolved "no GitLab API host; set GITLAB_API_HOST"
  fi
  [ -n "$GITLAB_API_HOST" ] ||
    fail gitlab_api_host_unresolved "no GitLab API host; set GITLAB_API_HOST"
  export GITLAB_API_HOST

  [ -n "${GITLAB_AI_REVIEW_TOKEN:-}" ] || GITLAB_AI_REVIEW_TOKEN="$(read_gitlab_token)"
  [ -n "${GITLAB_AI_REVIEW_TOKEN:-}" ] ||
    fail gitlab_token_missing "no GitLab token in the environment, the worker mount, or the glab login for $GITLAB_API_HOST"
  export GITLAB_AI_REVIEW_TOKEN

  local path encoded
  path="$(project_path)" || fail no_origin_remote "origin has no URL"
  encoded="$(encode_path "$path")"
  echo "review-mr: host=$GITLAB_API_HOST project=$path mr=$mr_iid log=$LOG" >&2

  # Reading the MR is also the proof that the credential works. A token
  # that cannot read answers 401 otherwise only when the review posts,
  # at the end of a run that costs tens of minutes.
  local meta
  meta="$(glab_api "projects/$encoded/merge_requests/$mr_iid" 2>>"$LOG")" ||
    fail gitlab_api_unreadable "cannot read !$mr_iid on $path through $GITLAB_API_HOST"

  if [ -z "${PROJECT_ID:-}" ]; then
    PROJECT_ID="$(printf '%s' "$meta" | jq -r '.project_id')"
  fi
  [ -n "${PROJECT_ID:-}" ] && [ "$PROJECT_ID" != "null" ] ||
    fail project_id_unresolved "cannot read the project id for $path"
  : "${TARGET_BRANCH:=$(printf '%s' "$meta" | jq -r '.target_branch')}"
  : "${BASE_SHA:=$(printf '%s' "$meta" | jq -r '.diff_refs.base_sha')}"
  : "${HEAD_SHA:=$(printf '%s' "$meta" | jq -r '.diff_refs.head_sha')}"
  for value in "$TARGET_BRANCH" "$BASE_SHA" "$HEAD_SHA"; do
    [ -n "$value" ] && [ "$value" != "null" ] ||
      fail mr_metadata_incomplete "!$mr_iid has no target branch or diff refs"
  done

  git fetch origin "$(target_refspec)" >>"$LOG" 2>&1 ||
    fail target_branch_unfetchable "cannot fetch origin/$TARGET_BRANCH"

  MR_IID="$mr_iid"

  local head_status=0
  fetch_mr_head "$mr_iid" "$HEAD_SHA" >/dev/null || head_status=$?
  case "$head_status" in
    1) fail mr_head_unfetchable "cannot fetch refs/merge-requests/$mr_iid/head" ;;
    2) fail mr_head_moved "!$mr_iid moved while the review was starting; see $LOG" ;;
  esac

  local base
  base="$(resolve_diff_base "$HEAD_SHA")" ||
    fail no_merge_base "no common ancestor of origin/$TARGET_BRANCH and $HEAD_SHA after deepening $MERGE_BASE_DEEPEN_STEPS times"
  echo "review-mr: diff base=$base head=$HEAD_SHA target=$TARGET_BRANCH" >&2

  local diff_file="$RUN_DIR/ai-review-diff.patch"
  git diff "$base" "$HEAD_SHA" >"$diff_file" ||
    fail diff_failed "git diff from $base to $HEAD_SHA failed"
  [ -s "$diff_file" ] || fail empty_diff "no changes between $base and $HEAD_SHA"

  local source_dir
  source_dir="$(source_tree "$HEAD_SHA")" ||
    fail mr_head_uncheckable "cannot place a worktree at $HEAD_SHA; see $LOG"

  echo "review-mr: project=$PROJECT_ID mr=$mr_iid target=$TARGET_BRANCH log=$LOG" >&2

  # The result is captured before the worktree goes, and a failure inside
  # run_ai_review prints its error line into the same capture.
  local result
  result="$(run_ai_review "$source_dir" "$diff_file" "$mr_iid")"

  [ "$source_dir" = "." ] || git worktree remove --force "$source_dir" >>"$LOG" 2>&1

  printf '%s\n' "$result"
}

self_test() {
  local tmp got rc
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  # project_path reads every remote spelling.
  git init -q "$tmp/repo" && cd "$tmp/repo" || return 1
  local url
  for url in "ssh://git@ssh.example.com/group/proj.git" \
    "git@ssh.example.com:group/proj.git" \
    "https://example.com/group/proj.git"; do
    git remote remove origin 2>/dev/null
    git remote add origin "$url"
    got="$(project_path)"
    [ "$got" = "group/proj" ] || {
      echo "self-test: $url gave $got" >&2
      return 1
    }
  done
  cd - >/dev/null || return 1

  [ "$(encode_path group/proj)" = "group%2Fproj" ] || {
    echo "self-test: encode_path" >&2
    return 1
  }

  # A held label with an all-zero line is raised to unknown=1.
  local clean="REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 threads=1"
  printf 'Code: Added ai-code-review::approved label.\nSecurity: Label held: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 (minor_threshold=2).\n' >"$tmp/held.log"
  got="$(reconcile_held_label "$clean" "$tmp/held.log" 2>/dev/null)"
  [ "$got" = "REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=1 threads=1" ] || {
    echo "self-test: a held label on an all-zero line must report unknown=1, got: $got" >&2
    return 1
  }

  # Both labels applied: the line stays untouched.
  printf 'Code: Added ai-code-review::approved label.\nSecurity: Added ai-security-review::approved label.\n' >"$tmp/clean.log"
  got="$(reconcile_held_label "$clean" "$tmp/clean.log" 2>/dev/null)"
  [ "$got" = "$clean" ] || {
    echo "self-test: a clean run must keep its line, got: $got" >&2
    return 1
  }

  # A real count already reads as findings.
  local findings="REVIEW_RESULT: critical=0 high=0 major=1 minor=0 suggestion=0 unknown=0 threads=1"
  got="$(reconcile_held_label "$findings" "$tmp/held.log" 2>/dev/null)"
  [ "$got" = "$findings" ] || {
    echo "self-test: a findings line must stay as it is, got: $got" >&2
    return 1
  }

  # Minor blocks only at the threshold: one is a contradiction, two are not.
  got="$(reconcile_held_label "REVIEW_RESULT: critical=0 high=0 major=0 minor=1 suggestion=0 unknown=0 threads=1" "$tmp/held.log" 2>/dev/null)"
  [ "$got" = "REVIEW_RESULT: critical=0 high=0 major=0 minor=1 suggestion=0 unknown=1 threads=1" ] || {
    echo "self-test: one Minor does not block, so a held label is a contradiction; got: $got" >&2
    return 1
  }
  got="$(reconcile_held_label "REVIEW_RESULT: critical=0 high=0 major=0 minor=2 suggestion=0 unknown=0 threads=2" "$tmp/held.log" 2>/dev/null)"
  [ "$got" = "REVIEW_RESULT: critical=0 high=0 major=0 minor=2 suggestion=0 unknown=0 threads=2" ] || {
    echo "self-test: two Minor block, so the line stands; got: $got" >&2
    return 1
  }

  # run_ai_review runs the binary from PATH with the MR-mode flags and
  # prints the reconciled result line. The fake holds a label, so the
  # all-zero line it prints must come back as unknown=1.
  mkdir -p "$tmp/bin"
  cat >"$tmp/bin/ai-review" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$AI_REVIEW_ARGV"
echo "fake ai-review diagnostics" >&2
echo "Code: Added ai-code-review::approved label."
echo "Security: Label held: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 (minor_threshold=2)."
echo "REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 threads=0"
EOF
  chmod +x "$tmp/bin/ai-review"
  # The worker's agent names the provider and no model, so the review
  # passes the provider and no --model, and ai-review applies its own
  # default. test-review-mr.sh drives every other resolution through this
  # same function.
  local worker_cli=codex
  got="$(
    export PATH="$tmp/bin:$PATH" AI_REVIEW_ARGV="$tmp/argv"
    export REIGN_FACTORY_HARNESS_AI_BINARY="$worker_cli" REIGN_FACTORY_HARNESS_AI_MODEL=""
    unset AI_REVIEW_PROVIDER AI_REVIEW_MODEL
    LOG="$tmp/run.log" GITLAB_API_HOST=gitlab.example.com PROJECT_ID=34 BASE_SHA=b HEAD_SHA=h
    : >"$LOG"
    run_ai_review "$tmp/src" "$tmp/diff.patch" 7 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=1 threads=0" ] || {
    echo "self-test: run_ai_review must print only the reconciled line, got: $got" >&2
    return 1
  }
  local argv want
  argv="$(tr '\n' ' ' <"$tmp/argv")"
  case "$argv" in
  *"--model"*)
    echo "self-test: an agent with no model must pass no --model: $argv" >&2
    return 1
    ;;
  esac
  for want in "review-all --provider $worker_cli --sandbox " \
    "--source $tmp/src " "--diff $tmp/diff.patch " \
    "${AI_REVIEW_FLAGS[*]} " \
    "--gitlab-url https://gitlab.example.com/api/v4 " "--project-id 34 --mr-iid 7 " "--base-sha b --head-sha h "; do
    case "$argv" in
    *"$want"*) ;;
    *)
      echo "self-test: ai-review argv lacks '$want': $argv" >&2
      return 1
      ;;
    esac
  done

  # A binary that fails without a result line is a review_failed error.
  printf '#!/bin/sh\necho "codex has no credential" >&2\nexit 1\n' >"$tmp/bin/ai-review"
  got="$(
    export PATH="$tmp/bin:$PATH" REIGN_FACTORY_HARNESS_AI_BINARY="$worker_cli"
    unset AI_REVIEW_PROVIDER AI_REVIEW_MODEL
    LOG="$tmp/fail.log" GITLAB_API_HOST=gitlab.example.com
    : >"$LOG"
    run_ai_review "$tmp/src" "$tmp/diff.patch" 7 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: error=review_failed" ] || {
    echo "self-test: a failed ai-review must give error=review_failed, got: $got" >&2
    return 1
  }

  # A worker CLI that is no ai-review provider stops the run before
  # ai-review starts, with its own reason.
  got="$(
    export PATH="$tmp/bin:$PATH" REIGN_FACTORY_HARNESS_AI_BINARY=copilot
    unset AI_REVIEW_PROVIDER
    LOG="$tmp/unknown.log"
    : >"$LOG"
    run_ai_review "$tmp/src" "$tmp/diff.patch" 7 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: error=ai_review_provider_unknown" ] || {
    echo "self-test: an unknown worker CLI must give error=ai_review_provider_unknown, got: $got" >&2
    return 1
  }

  # No binary on PATH stops the preflight before any GitLab call.
  got="$(PATH="" require_tools 2>/dev/null)"
  [ "$got" = "REVIEW_RESULT: error=ai_review_missing" ] || {
    echo "self-test: an empty PATH must give error=ai_review_missing, got: $got" >&2
    return 1
  }

  # Every early exit prints one REVIEW_RESULT line. A directory that is
  # not a git worktree is the cheapest one to trigger.
  got="$(cd "$tmp" && bash "$script_dir/$(basename "${BASH_SOURCE[0]}")" 1 2>/dev/null)"
  rc=$?
  [ "$rc" -eq 0 ] || {
    echo "self-test: a handled failure must exit 0, got $rc" >&2
    return 1
  }
  case "$got" in
  "REVIEW_RESULT: error="*) ;;
  *)
    echo "self-test: want a REVIEW_RESULT error line, got: $got" >&2
    return 1
    ;;
  esac

  echo "review-mr self-test passed"
}

# Dispatch only when the script is run, so a test can source it and drive
# one function against a git fixture of its own.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
  --self-test)
    self_test
    exit $?
    ;;
  "")
    echo "usage: review-mr.sh <MR_IID>" >&2
    echo "REVIEW_RESULT: error=no_mr_iid"
    exit 0
    ;;
  *)
    run_review "$1"
    ;;
  esac
fi
