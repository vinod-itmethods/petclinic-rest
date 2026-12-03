#!/usr/bin/env bash
# Stack-aware triage for review-mr. For each unresolved inline thread on an
# MR, finds the first downstream stacked MR that touched the flagged file and
# hands back its diff, so the agent adapts an existing fix instead of writing
# one. Prints one JSON object:
#
#   { mr, source_branch, downstream: [{iid, source_branch, target_branch, title}],
#     tips: [branch], threads: [{discussion_id, file, line, triage, reason,
#     source_mr?: {iid, branch, target, title, commit}, reference_diff?,
#     reference_tests?: [{path, diff}]}], table }
#
# triage is "fix locally" or "reference". A downstream MR that touched the
# file at another spot still comes back as a reference: the agent reads the
# diff and decides. Every lookup failure is "fix locally" with its reason.
#
# Usage: stack-triage.sh <mr-iid> [--project <path-or-id>]
#   --project defaults to :id (glab resolves it from the git remote). Pass
#   the URL-encoded path when the remote host differs from GITLAB_HOST.

set -uo pipefail

TEST_FILE_RE='(_test\.go|\.spec\.[jt]sx?|\.test\.[jt]sx?)$'
CHAIN_LIMIT=50

# --- pure (tested) -----------------------------------------------------------

# stdin: chain JSON. stdout: tips, the members no other member targets.
chain_tips() {
  jq -c '. as $all | [.[] | select(.source_branch as $sb | [$all[] | select(.target_branch == $sb)] | length == 0) | .source_branch]'
}

# stdin: changed-files list, one per line. stdout: the test files among them.
test_files() {
  grep -E "$TEST_FILE_RE" || true
}

# stdin: result JSON without table. stdout: the same with the markdown table.
add_table() {
  jq '. + {table: (
    ["### Stack-Aware Triage", "",
     "**Downstream MRs:** \(.downstream | length) (\(if (.downstream | length) > 0 then [.downstream[] | "!\(.iid)"] | join(", ") else "none" end))",
     "**Stack tip(s):** \(if (.tips | length) > 0 then .tips | join(", ") else "none" end)", "",
     "| Thread | File:Line | Triage | Source MR |",
     "|--------|-----------|--------|-----------|"]
    + [.threads[] | "| \(.discussion_id) | \(.file):\(.line) | \(if .triage == "reference" then "Reference from !\(.source_mr.iid)" else "Fix locally" end) | \(if .source_mr then "!\(.source_mr.iid): \"\(.source_mr.title)\"" else "" end) |"]
  ) | join("\n")}'
}

# --- io ---------------------------------------------------------------------

api() { glab api "$@"; }

fetch_branch() {
  git fetch -q origin "$1" 2>/dev/null || { sleep 1; git fetch -q origin "$1" 2>/dev/null; }
}

# $1 target, $2 source: files the MR changed, one per line.
changed_files() {
  git diff --name-only "origin/$1..origin/$2" 2>/dev/null
}

# Walks target_branch edges from the source branch. stdout: chain JSON,
# nearest first.
downstream_chain() {
  local project="$1" source="$2"
  local chain='[]' queue=("$source") visited=("$source") cur kids kid sb hops=0
  while [ ${#queue[@]} -gt 0 ] && [ $hops -lt $CHAIN_LIMIT ]; do
    cur="${queue[0]}"; queue=("${queue[@]:1}"); hops=$((hops + 1))
    kids=$(api "projects/$project/merge_requests?state=opened&per_page=100&target_branch=$cur" 2>/dev/null \
      | jq -c '.[] | {iid, source_branch, target_branch, title}') || continue
    while IFS= read -r kid; do
      [ -z "$kid" ] && continue
      sb=$(jq -r .source_branch <<<"$kid")
      printf '%s\n' "${visited[@]}" | grep -qxF "$sb" && continue
      visited+=("$sb"); queue+=("$sb")
      chain=$(jq -c --argjson k "$kid" '. + [$k]' <<<"$chain")
    done <<<"$kids"
  done
  printf '%s\n' "$chain"
}

# $1 chain JSON, $2 thread JSON: the thread with its triage.
triage_thread() {
  local chain="$1" thread="$2" file mr t s files reason="no downstream MR touched the file"
  file=$(jq -r .file <<<"$thread")
  while IFS= read -r mr; do
    [ -z "$mr" ] && continue
    t=$(jq -r .target_branch <<<"$mr"); s=$(jq -r .source_branch <<<"$mr")
    files=$(changed_files "$t" "$s") || { reason="downstream changed-files lookup failed"; continue; }
    grep -qxF "$file" <<<"$files" || continue
    reference_thread "$mr" "$thread" "$files" || \
      jq -c '. + {triage: "fix locally", reason: "downstream reference lookup failed"}' <<<"$thread"
    return
  done < <(jq -c '.[]' <<<"$chain")
  jq -c --arg reason "$reason" '. + {triage: "fix locally", reason: $reason}' <<<"$thread"
}

# $1 MR JSON, $2 thread JSON, $3 changed files. Bulk diffs never enter argv.
reference_thread() (
  local mr="$1" thread="$2" files="$3" tmp t s file commit p
  tmp=$(mktemp -d) || return 1
  trap 'rm -rf "$tmp"' EXIT
  t=$(jq -r .target_branch <<<"$mr"); s=$(jq -r .source_branch <<<"$mr")
  file=$(jq -r .file <<<"$thread")
  commit=$(git log --oneline -1 "origin/$s" -- "$file" 2>/dev/null) || return 1
  git diff "origin/$t..origin/$s" -- "$file" >"$tmp/diff" 2>/dev/null || return 1
  : >"$tmp/tests"
  while IFS= read -r p; do
    [ -z "$p" ] && continue
    git diff "origin/$t..origin/$s" -- "$p" >"$tmp/test-diff" 2>/dev/null || return 1
    jq -cn --arg path "$p" --rawfile diff "$tmp/test-diff" \
      '{path: $path, diff: $diff}' >>"$tmp/tests" || return 1
  done < <(test_files <<<"$files")
  jq -c --argjson mr "$mr" --arg commit "$commit" \
    --rawfile diff "$tmp/diff" --slurpfile tests "$tmp/tests" \
    '. + {triage: "reference", reason: "downstream MR touched the file",
          source_mr: {iid: $mr.iid, branch: $mr.source_branch, target: $mr.target_branch, title: $mr.title, commit: $commit},
          reference_diff: $diff, reference_tests: $tests}' <<<"$thread"
)

main() (
  local project=":id" iid=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --project) project="$2"; shift 2 ;;
      *) iid="${1#!}"; shift ;;
    esac
  done
  if ! [[ "$iid" =~ ^[0-9]+$ ]]; then
    echo "usage: stack-triage.sh <mr-iid> [--project <path-or-id>]" >&2
    return 2
  fi

  local mr source threads chain tips tmp t
  tmp=$(mktemp -d) || return 1
  trap 'rm -rf "$tmp"' EXIT
  : >"$tmp/results"
  mr=$(api "projects/$project/merge_requests/$iid") || return 1
  source=$(jq -r .source_branch <<<"$mr")
  threads=$(api --paginate "projects/$project/merge_requests/$iid/discussions?per_page=100" \
    | jq -c -s 'add // [] | [.[] | select(.notes[0].resolvable == true and (.notes[0].resolved | not) and .notes[0].position != null)
        | {discussion_id: .id, file: .notes[0].position.new_path, line: .notes[0].position.new_line}
        | select(.file != null and .line != null)]')

  chain='[]'; tips='[]'
  if [ "$(jq length <<<"$threads")" -gt 0 ]; then
    chain=$(downstream_chain "$project" "$source")
    tips=$(chain_tips <<<"$chain")
    if [ "$(jq length <<<"$chain")" -gt 0 ]; then
      fetch_branch "$source"
      for b in $(jq -r '.[].source_branch' <<<"$chain"); do fetch_branch "$b"; done
      while IFS= read -r t; do
        [ -z "$t" ] && continue
        triage_thread "$chain" "$t" || return 1
      done < <(jq -c '.[]' <<<"$threads") >"$tmp/results"
    else
      jq -c '.[] | . + {triage: "fix locally", reason: "no downstream MR"}' <<<"$threads" >"$tmp/results"
    fi
  fi

  jq -n --argjson iid "$iid" --arg source "$source" --argjson chain "$chain" --argjson tips "$tips" --slurpfile threads "$tmp/results" \
    '{mr: $iid, source_branch: $source, downstream: $chain, tips: $tips, threads: $threads}' | add_table
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
