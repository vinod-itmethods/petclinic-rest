#!/usr/bin/env bash
# usage: review-pr.sh <pull request URL>
#   e.g. review-pr.sh https://github.com/acme/widgets/pull/42
#
# Runs one AI review of a GitHub pull request with the ai-review binary and
# prints the REVIEW_RESULT line on every exit path, as review-mr.sh does for
# a GitLab merge request. It reuses that script's functions.
#
# Every GitHub call goes through the repository's Reign Gateway route and
# carries the run's Gateway credential. The script reads no GitHub token
# and never calls GitHub itself (ADR-0049, ADR-0064). Git goes through the
# worker's Gateway Git remote, which the runtime configures as origin.
#
# Required environment, which the worker runtime stamps:
#   REIGN_GATEWAY_CODE_HOST_API_URL  Gateway route of the repository's GitHub API
#   REIGN_WORKER_RUN_CREDENTIAL_FILE the run credential; one key serves every
#                                    route of the worker's grant (ADR-0065)
# Optional:
#   REIGN_GATEWAY_CA_FILE            PEM of a private Gateway CA; defaults to
#                                    the platform trust bundle when mounted
#   REVIEW_RUN_DIR AI_REVIEW_PROVIDER AI_REVIEW_MODEL, as in review-mr.sh
#
# Run: bash .agents/skills/review-ai/scripts/review-pr.sh https://github.com/acme/widgets/pull/42
# Self-test: add --self-test.

set -uo pipefail

pr_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# review-mr.sh dispatches only when it is run, so sourcing it defines fail,
# the merge-base search, the MR-head worktree and the label reconciliation.
# shellcheck source=review-mr.sh
. "$pr_script_dir/review-mr.sh" 2>/dev/null || {
  echo "review-pr: no review-mr.sh beside $pr_script_dir/review-pr.sh" >&2
  echo "REVIEW_RESULT: error=review_mr_script_missing"
  exit 0
}

# github-gateway.sh holds the Gateway call every GitHub worker tool makes.
# shellcheck source=github-gateway.sh
. "$pr_script_dir/github-gateway.sh" || {
  echo "review-pr: no github-gateway.sh beside $pr_script_dir/review-pr.sh" >&2
  echo "REVIEW_RESULT: error=review_mr_script_missing"
  exit 0
}

# mr_head_refspec replaces the GitLab merge request ref with the pull
# request's head branch. Only same-repository pull requests are reviewed,
# and the Gateway Git route serves the assignment's branches, not
# refs/pull/*. The local name stays origin/mr-<n>, which fetch_mr_head reads.
mr_head_refspec() {
  printf '+refs/heads/%s:refs/remotes/origin/mr-%s\n' "$SOURCE_BRANCH" "$1"
}

# run_ai_review_pr SOURCE_DIR DIFF_FILE runs both reviews against the pull
# request and prints the reconciled REVIEW_RESULT line.
run_ai_review_pr() {
  review_provider
  local ca=() code_prompt security_prompt
  [ -n "${REIGN_GATEWAY_CA_FILE:-}" ] && ca=(--gateway-ca-file "$REIGN_GATEWAY_CA_FILE")
  code_prompt="$(review_prompt_file code "$1" "$2")"
  security_prompt="$(review_prompt_file security "$1" "$2")"
  ai-review review-all \
    "${AI_REVIEW_PROVIDER_ARGS[@]}" \
    "${AI_REVIEW_FLAGS[@]}" \
    --source "$1" \
    --code-prompt-file "$code_prompt" \
    --security-prompt-file "$security_prompt" \
    --diff "$2" \
    --code-host github \
    --github-route-url "$REIGN_GATEWAY_CODE_HOST_API_URL" \
    --repository "$REPOSITORY" --pr-number "$PR_NUMBER" \
    --gateway-token-file "$REIGN_WORKER_RUN_CREDENTIAL_FILE" ${ca[@]+"${ca[@]}"} \
    --head-sha "$HEAD_SHA" </dev/null 2>>"$LOG" | tee -a "$LOG" >&2
  local status="${PIPESTATUS[0]}"

  local result
  result="$(grep -a '^REVIEW_RESULT:' "$LOG" | tail -1)"
  if [ -n "$result" ]; then
    reconcile_held_label "$result" "$LOG"
    return 0
  fi

  [ "$status" -eq 0 ] || fail review_failed "ai-review exited $status; see $LOG"
  fail no_review_result "ai-review exited 0 with no REVIEW_RESULT line; see $LOG"
}

# read_pr sets TARGET_BRANCH, SOURCE_BRANCH and HEAD_SHA from the pull
# request, or stops the run.
read_pr() {
  local meta
  meta="$(gateway_request GET "/repos/$REPOSITORY/pulls/$PR_NUMBER" 2>>"$LOG")" ||
    fail github_api_unreadable "cannot read $REPOSITORY#$PR_NUMBER through the Gateway route"

  TARGET_BRANCH="$(printf '%s' "$meta" | jq -r '.base.ref // empty')"
  SOURCE_BRANCH="$(printf '%s' "$meta" | jq -r '.head.ref // empty')"
  HEAD_SHA="$(printf '%s' "$meta" | jq -r '.head.sha // empty')"
  # GitHub names are case-insensitive, so compare the repository ids.
  local head_repo base_repo
  head_repo="$(printf '%s' "$meta" | jq -r '.head.repo.id // empty')"
  base_repo="$(printf '%s' "$meta" | jq -r '.base.repo.id // empty')"

  [ -n "$TARGET_BRANCH" ] && [ -n "$SOURCE_BRANCH" ] && [ -n "$HEAD_SHA" ] ||
    fail mr_metadata_incomplete "$REPOSITORY#$PR_NUMBER has no base branch, head branch, or head sha"
  [ -n "$head_repo" ] && [ "$head_repo" = "$base_repo" ] ||
    fail pr_from_fork "$REPOSITORY#$PR_NUMBER comes from another or a deleted repository; only same-repository pull requests are reviewed"
  git check-ref-format --branch "$SOURCE_BRANCH" >/dev/null 2>&1 &&
    git check-ref-format --branch "$TARGET_BRANCH" >/dev/null 2>&1 ||
    fail unsafe_branch "$REPOSITORY#$PR_NUMBER names a branch git refuses"
}

run_review_pr() {
  parse_pr_url "$1" || fail no_pr_url "want a pull request URL like https://github.com/owner/repo/pull/42, got: $1"

  local root
  root="$(git rev-parse --show-toplevel 2>/dev/null)"
  [ -n "$root" ] || fail not_a_repo "not inside a git worktree"
  cd "$root" || fail not_a_repo "cannot enter $root"

  # As in review-mr.sh: a worker mounts the run credential beside a
  # checkout the pull request's author wrote, so refuse the workspace copy.
  if [ -n "${REIGN_WORKER_RUN_CREDENTIAL_FILE:-}" ]; then
    case "$pr_script_dir/" in
    "$root"/*)
      fail review_script_untrusted \
        "refusing to run from the reviewed workspace $root; materialize the scripts from the default branch first"
      ;;
    esac
  fi

  command -v ai-review >/dev/null 2>&1 ||
    fail ai_review_missing "no ai-review on PATH; run forge setup (installs it from tools/gotools)"
  command -v curl >/dev/null 2>&1 || fail curl_missing "no curl on PATH"
  command -v jq >/dev/null 2>&1 || fail jq_missing "no jq on PATH"

  REIGN_GATEWAY_CA_FILE="$(gateway_ca_file)"

  [ -n "${REIGN_GATEWAY_CODE_HOST_API_URL:-}" ] ||
    fail gateway_route_missing "no REIGN_GATEWAY_CODE_HOST_API_URL: a GitHub review runs only through a Gateway route"
  [ -r "${REIGN_WORKER_RUN_CREDENTIAL_FILE:-}" ] ||
    fail gateway_credential_missing "no readable REIGN_WORKER_RUN_CREDENTIAL_FILE"

  review_provider
  echo "review-pr: provider=$AI_REVIEW_RESOLVED_PROVIDER model=${AI_REVIEW_RESOLVED_MODEL:-ai-review default} ($AI_REVIEW_RESOLVED_SOURCE)" >&2

  RUN_DIR="${REVIEW_RUN_DIR:-$(mktemp -d)}"
  mkdir -p "$RUN_DIR" || fail run_dir_unwritable "cannot create $RUN_DIR"
  LOG="$RUN_DIR/review.log"
  : >"$LOG"

  read_pr
  BASE_SHA=""
  MR_IID="$PR_NUMBER"
  echo "review-pr: repository=$REPOSITORY pr=$PR_NUMBER head=$HEAD_SHA target=$TARGET_BRANCH log=$LOG" >&2

  git fetch origin "$(target_refspec)" >>"$LOG" 2>&1 ||
    fail target_branch_unfetchable "cannot fetch origin/$TARGET_BRANCH"

  local head_status=0
  fetch_mr_head "$PR_NUMBER" "$HEAD_SHA" >/dev/null || head_status=$?
  case "$head_status" in
  1) fail mr_head_unfetchable "cannot fetch $SOURCE_BRANCH" ;;
  2) fail mr_head_moved "$REPOSITORY#$PR_NUMBER moved while the review was starting; see $LOG" ;;
  esac

  # GitHub shows the pull request as the diff from the merge base.
  local base
  base="$(resolve_diff_base "$HEAD_SHA")" ||
    fail no_merge_base "no common ancestor of origin/$TARGET_BRANCH and $HEAD_SHA after deepening $MERGE_BASE_DEEPEN_STEPS times"

  local diff_file="$RUN_DIR/ai-review-diff.patch"
  git diff "$base" "$HEAD_SHA" >"$diff_file" || fail diff_failed "git diff from $base to $HEAD_SHA failed"
  [ -s "$diff_file" ] || fail empty_diff "no changes between $base and $HEAD_SHA"

  local source_dir
  source_dir="$(source_tree "$HEAD_SHA")" || fail mr_head_uncheckable "cannot place a worktree at $HEAD_SHA; see $LOG"

  local result
  result="$(run_ai_review_pr "$source_dir" "$diff_file")"

  [ "$source_dir" = "." ] || git worktree remove --force "$source_dir" >>"$LOG" 2>&1

  printf '%s\n' "$result"
}

pr_self_test() {
  local tmp got
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  parse_pr_url "https://github.com/acme/widgets/pull/42" &&
    [ "$REPOSITORY" = "acme/widgets" ] && [ "$PR_NUMBER" = "42" ] || {
    echo "self-test: parse_pr_url" >&2
    return 1
  }
  local url
  for url in "https://gitlab.example.com/g/p/-/merge_requests/3" "https://github.com/acme/widgets/pull/x" \
    "https://github.com/acme/../pull/1" "http://github.com/acme/widgets/pull/1"; do
    if parse_pr_url "$url"; then
      echo "self-test: parse_pr_url accepted $url" >&2
      return 1
    fi
  done

  mkdir -p "$tmp/bin"
  printf 'run-key-123\n' >"$tmp/token"

  # read_pr takes the branches and head from the pull request, and refuses a
  # head in another repository by id, whatever the names' case.
  local pr='{"base":{"ref":"main","repo":{"id":7}},"head":{"ref":"feat/x","sha":"abc","repo":{"id":7}}}'
  local fork='{"base":{"ref":"main","repo":{"id":7}},"head":{"ref":"feat/x","sha":"abc","repo":{"id":8}}}'
  # github-gateway.sh's own self-test covers the call; this one stubs it.
  gateway_request() { printf '%s\n' "$PR_BODY"; }
  got="$(
    PR_BODY="$pr" LOG="$tmp/read.log" REPOSITORY=Acme/Widgets PR_NUMBER=42
    read_pr && printf '%s %s %s\n' "$TARGET_BRANCH" "$SOURCE_BRANCH" "$HEAD_SHA"
  )"
  [ "$got" = "main feat/x abc" ] || {
    echo "self-test: read_pr gave: $got" >&2
    return 1
  }
  got="$(
    PR_BODY="$fork" LOG="$tmp/read.log" REPOSITORY=acme/widgets PR_NUMBER=42
    read_pr 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: error=pr_from_fork" ] || {
    echo "self-test: a fork head gave: $got" >&2
    return 1
  }

  # run_ai_review_pr passes the GitHub flags and no GitLab ones. The
  # worker's agent names the provider.
  local worker_cli=claude
  cat >"$tmp/bin/ai-review" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$AI_REVIEW_ARGV"
echo "REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 threads=0"
EOF
  chmod +x "$tmp/bin/ai-review"
  mkdir -p "$tmp/.ai-review" "$tmp/src"
  printf '# code\n' >"$tmp/.ai-review/code-review.md"
  printf '# security\n' >"$tmp/.ai-review/security-review.md"
  got="$(
    cd "$tmp" || exit 1
    export PATH="$tmp/bin:$PATH" AI_REVIEW_ARGV="$tmp/argv" REIGN_FACTORY_HARNESS_AI_BINARY="$worker_cli"
    unset AI_REVIEW_PROVIDER AI_REVIEW_MODEL
    LOG="$tmp/run.log" REPOSITORY=acme/widgets PR_NUMBER=42 HEAD_SHA=h
    REIGN_GATEWAY_CODE_HOST_API_URL="https://gw.example.com/r/7" REIGN_WORKER_RUN_CREDENTIAL_FILE="$tmp/token"
    : >"$LOG"
    run_ai_review_pr "$tmp/src" "$tmp/diff.patch" 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: critical=0 high=0 major=0 minor=0 suggestion=0 unknown=0 threads=0" ] || {
    echo "self-test: run_ai_review_pr printed: $got" >&2
    return 1
  }
  local argv want
  argv="$(tr '\n' ' ' <"$tmp/argv")"
  for want in "review-all --provider $worker_cli " "--code-host github " \
    "--github-route-url https://gw.example.com/r/7 " "--repository acme/widgets --pr-number 42 " \
    "--gateway-token-file $tmp/token " "--head-sha h "; do
    case "$argv" in
    *"$want"*) ;;
    *)
      echo "self-test: ai-review argv lacks '$want': $argv" >&2
      return 1
      ;;
    esac
  done
  # Both prompts carry the repository toolchain block, as in review-mr.sh.
  case "$argv" in
  *"--code-prompt-file $tmp/code-review.md --security-prompt-file $tmp/security-review.md "*) ;;
  *)
    echo "self-test: ai-review argv lacks the rendered prompts: $argv" >&2
    return 1
    ;;
  esac
  [ "$(head -1 "$tmp/code-review.md")" = "## Repository toolchain" ] &&
    [ "$(head -1 "$tmp/security-review.md")" = "## Repository toolchain" ] || {
    echo "self-test: the rendered prompts lack the toolchain block" >&2
    return 1
  }
  case "$argv" in
  *--gitlab-url* | *run-key-123*)
    echo "self-test: ai-review argv carries a GitLab flag or the credential: $argv" >&2
    return 1
    ;;
  esac

  # Without a Gateway route the run stops before any call.
  git init -q "$tmp/repo" || return 1
  got="$(
    cd "$tmp/repo" || exit 1
    export PATH="$tmp/bin:$PATH"
    unset REIGN_GATEWAY_CODE_HOST_API_URL
    REIGN_WORKER_RUN_CREDENTIAL_FILE="$tmp/token"
    run_review_pr "https://github.com/acme/widgets/pull/42" 2>/dev/null
  )"
  [ "$got" = "REVIEW_RESULT: error=gateway_route_missing" ] || {
    echo "self-test: a run without a Gateway route gave: $got" >&2
    return 1
  }

  echo "review-pr self-test passed"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
  --self-test)
    pr_self_test
    exit $?
    ;;
  "")
    echo "usage: review-pr.sh <pull request URL>" >&2
    echo "REVIEW_RESULT: error=no_pr_url"
    exit 0
    ;;
  *)
    run_review_pr "$1"
    ;;
  esac
fi
