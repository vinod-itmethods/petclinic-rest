#!/usr/bin/env bash
# github-ci-status.sh — the CI state of a branch on a GitHub repository,
# read through the repository's Reign Gateway route.
#
# Usage:
#   github-ci-status.sh [<branch>]     # default: the current branch
#   github-ci-status.sh --self-test
#
# Prints one JSON object:
#   {"state":"success|failure|canceled|pending|unknown|none","checks":[{"name","state"}]}
# It joins GitHub's two CI surfaces at the branch head: check runs (GitHub
# Actions and Apps) and commit statuses (external CI). Any failed check
# fails the branch; else any cancelled one cancels it, and any unfinished
# one leaves it pending. A branch with neither reports none, and one whose
# check runs did not fit one page reports unknown. Exits 1 when either read
# fails.
#
# The repository is REIGN_CODE_HOST_REPOSITORY (owner/name); the route and
# the credential are those github-gateway.sh reads. A run grant admits both
# reads only for the run's own branch.

# shellcheck source=github-gateway.sh
. "$(dirname "${BASH_SOURCE[0]}")/github-gateway.sh" || {
  echo "github-ci-status: github-gateway.sh is missing" >&2
  exit 1
}

# STATUS_JQ joins {runs, statuses} into the result, by the rules the
# supervisor's GitHub host reads CI with: a check run's conclusion counts
# once its status is completed, failure, timed_out, startup_failure,
# action_required and stale fail, and a branch whose only unsuccessful
# checks were cancelled is canceled rather than failed. Commit statuses
# count by GitHub's combined state, which covers every status. The route
# reads one page of check runs, so a branch with more is unknown unless a
# run on that page already failed.
STATUS_JQ='
  def run_state:
    if .status != "completed" then "pending"
    elif .conclusion | IN("failure", "timed_out", "startup_failure", "action_required", "stale") then "failure"
    elif .conclusion == "cancelled" then "canceled"
    else "success" end;
  def status_state:
    if . == "success" then "success" elif . == "pending" then "pending" else "failure" end;
  [.runs.check_runs[]? | {name, state: run_state}] as $runs
  | [.statuses.statuses[]? | {name: .context, state: (.state | status_state)}] as $statuses
  | (($runs | map(.state))
     + (if (.statuses.total_count // ($statuses | length)) > 0 then [.statuses.state | status_state] else [] end)) as $states
  | {
      state: (if any($states[]; . == "failure") then "failure"
              elif (.runs.total_count // ($runs | length)) > ($runs | length) then "unknown"
              elif ($states | length) == 0 then "none"
              elif any($states[]; . == "canceled") then "canceled"
              elif any($states[]; . == "pending") then "pending"
              else "success" end),
      checks: ($runs + $statuses)
    }
'

# ci_status [BRANCH] prints the result for BRANCH, the current branch by
# default.
ci_status() {
  local branch="${1:-$(git branch --show-current)}" runs statuses
  [ -n "$branch" ] || {
    echo "github-ci-status: not on a branch and none named" >&2
    return 2
  }
  [ -n "${REIGN_CODE_HOST_REPOSITORY:-}" ] || {
    echo "github-ci-status: no REIGN_CODE_HOST_REPOSITORY; CI is read only through the Gateway route" >&2
    return 1
  }
  local commit="/repos/$REIGN_CODE_HOST_REPOSITORY/commits/$branch"
  runs="$(gateway_request GET "$commit/check-runs")" || {
    echo "github-ci-status: cannot read the check runs of $branch" >&2
    return 1
  }
  statuses="$(gateway_request GET "$commit/status")" || {
    echo "github-ci-status: cannot read the commit statuses of $branch" >&2
    return 1
  }
  jq -cn --argjson runs "$runs" --argjson statuses "$statuses" "{runs: \$runs, statuses: \$statuses} | $STATUS_JQ"
}

self_test() {
  local got pass=0 fail=0

  check() {
    if [ "$2" = "$3" ]; then
      echo "  ok  $1"
      pass=$((pass + 1))
    else
      echo "  FAIL $1: got $2, want $3" >&2
      fail=$((fail + 1))
    fi
  }

  state() {
    jq -rn --argjson runs "$1" --argjson statuses "$2" "{runs: \$runs, statuses: \$statuses} | $STATUS_JQ | .state"
  }

  local none='{"check_runs":[]}' nostatus='{"state":"pending","statuses":[]}'
  check "no CI is none, not pending" "$(state "$none" "$nostatus")" none
  check "a passed run passes" "$(state '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' "$nostatus")" success
  check "a skipped run passes" "$(state '{"check_runs":[{"name":"a","status":"completed","conclusion":"skipped"},{"name":"b","status":"completed","conclusion":"success"}]}' "$nostatus")" success
  check "a running run is pending" "$(state '{"check_runs":[{"name":"test","status":"in_progress","conclusion":null}]}' "$nostatus")" pending
  check "a cancelled run is canceled, not failed" "$(state '{"check_runs":[{"name":"a","status":"in_progress"},{"name":"b","status":"completed","conclusion":"cancelled"}]}' "$nostatus")" canceled
  check "a failed run fails over a running one" "$(state '{"check_runs":[{"name":"a","status":"in_progress"},{"name":"b","status":"completed","conclusion":"timed_out"}]}' "$nostatus")" failure
  check "an errored status fails" "$(state "$none" '{"state":"failure","statuses":[{"context":"ci/x","state":"error"}]}')" failure
  check "a failure outside the listed statuses fails" "$(state "$none" '{"state":"failure","total_count":120,"statuses":[{"context":"ci/x","state":"success"}]}')" failure
  check "check runs beyond the first page are unknown" "$(state '{"total_count":31,"check_runs":[{"name":"a","status":"completed","conclusion":"success"}]}' "$nostatus")" unknown
  check "a failure on the first page still fails" "$(state '{"total_count":31,"check_runs":[{"name":"a","status":"completed","conclusion":"failure"}]}' "$nostatus")" failure
  check "a pending status is pending" "$(state "$none" '{"state":"pending","statuses":[{"context":"ci/x","state":"pending"}]}')" pending

  # ci_status reads both surfaces of the named branch through the route.
  gateway_request() {
    printf '%s %s\n' "$1" "$2" >>"$REQUESTS"
    case "$2" in
    */check-runs) echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' ;;
    */status) echo '{"state":"success","statuses":[{"context":"ci/ext","state":"success"}]}' ;;
    esac
  }
  REQUESTS="$(mktemp)"
  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets ci_status reign/eng-7)"
  check "ci_status joins both surfaces" "$got" '{"state":"success","checks":[{"name":"test","state":"success"},{"name":"ci/ext","state":"success"}]}'
  check "ci_status reads the branch's runs and statuses" "$(tr '\n' ';' <"$REQUESTS")" \
    "GET /repos/acme/widgets/commits/reign/eng-7/check-runs;GET /repos/acme/widgets/commits/reign/eng-7/status;"
  rm -f "$REQUESTS"

  echo "github-ci-status self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  if [ "${1:-}" = --self-test ]; then
    self_test
    exit $?
  fi
  ci_status "$@"
fi
