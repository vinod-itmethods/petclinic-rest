#!/usr/bin/env bash
# Network-free tests for stack-triage.sh output and lookup fallbacks.
#
# Run:  bash .agents/skills/review-mr/scripts/test-stack-triage.sh

set -uo pipefail

# shellcheck source=stack-triage.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stack-triage.sh"

pass=0
fail=0

check() {
  local name="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then
    echo "  ok  $name"; pass=$((pass + 1))
  else
    echo "  FAIL $name" >&2; echo "    want: $want" >&2; echo "    got:  $got" >&2; fail=$((fail + 1))
  fi
}

chain='[{"iid":2,"source_branch":"b","target_branch":"a","title":"B"},{"iid":3,"source_branch":"c","target_branch":"b","title":"C"}]'
check "chain_tips: the last member of a linear stack" "$(chain_tips <<<"$chain")" '["c"]'

branching='[{"iid":2,"source_branch":"b","target_branch":"a","title":"B"},{"iid":3,"source_branch":"c","target_branch":"a","title":"C"}]'
check "chain_tips: both branches of a fork" "$(chain_tips <<<"$branching")" '["b","c"]'

check "chain_tips: empty chain" "$(chain_tips <<<'[]')" '[]'

check "test_files: go and ts test files only" \
  "$(printf 'a/b_test.go\na/b.go\nx/y.spec.ts\nx/y.test.tsx\nREADME.md\n' | test_files | tr "\n" "," | sed "s/,$//")" \
  'a/b_test.go,x/y.spec.ts,x/y.test.tsx'

check "test_files: none" "$(printf 'a/b.go\n' | test_files | tr "\n" "," | sed "s/,$//")" ''

table=$(jq -n '{downstream: [{iid: 3}], tips: ["c"], threads: [
  {discussion_id: "t1", file: "f.go", line: 3, triage: "reference", source_mr: {iid: 3, title: "C"}},
  {discussion_id: "t2", file: "g.go", line: 9, triage: "fix locally"}]}' | add_table | jq -r .table)
check "add_table: reference row" "$(grep -c '| t1 | f.go:3 | Reference from !3 | !3: "C" |' <<<"$table")" '1'
check "add_table: local row" "$(grep -c '| t2 | g.go:9 | Fix locally |  |' <<<"$table")" '1'
check "add_table: header" "$(grep -c '\*\*Downstream MRs:\*\* 1 (!3)' <<<"$table")" '1'

fixture_dir=$(mktemp -d)
trap 'rm -rf "$fixture_dir"' EXIT
mkdir "$fixture_dir/scratch"
export TMPDIR="$fixture_dir/scratch"
arg_limit=$(getconf ARG_MAX)
jq -nr --argjson count "$((arg_limit / 8 + 1024))" '"x" * $count + "\nquoted \"text\" and \\ slash\n"' >"$fixture_dir/diff"

api() {
  case "$*" in
    *discussions*)
      if [ "${scenario:-}" = no_threads ]; then printf '[]\n'; return; fi
      printf '%s\n' '[{"id":"t1","notes":[{"resolvable":true,"resolved":false,"position":{"new_path":"f.go","new_line":3}}]},{"id":"t2","notes":[{"resolvable":true,"resolved":false,"position":{"new_path":"missing.go","new_line":9}}]}]'
      ;;
    *target_branch=a*)
      if [ "${scenario:-}" = no_downstream ]; then printf '[]\n'; return; fi
      printf '%s\n' '[{"iid":2,"source_branch":"b","target_branch":"a","title":"B"}]'
      ;;
    *target_branch=*) printf '%s\n' '[]' ;;
    *) printf '%s\n' '{"source_branch":"a"}' ;;
  esac
}
fetch_branch() { return 0; }
changed_files() {
  [ "${lookup_failure:-}" != files ] || return 1
  printf 'f.go\n'
  [ "${scenario:-}" != no_tests ] || return 0
  for ((i = 1; i <= 8; i++)); do printf 'test%s_test.go\n' "$i"; done
}
git() {
  case "$1" in
    log)
      [ "${lookup_failure:-}" != commit ] || return 1
      printf 'abc123 downstream fix\n'
      ;;
    diff)
      [ "${lookup_failure:-}" != diff ] || return 1
      if [ "${lookup_failure:-}" = test ] && [ "${*: -1}" = test4_test.go ]; then return 1; fi
      cat "$fixture_dir/diff"
      ;;
    *) return 1 ;;
  esac
}

check "large downstream: main exits successfully" "$(main 1 >"$fixture_dir/result.json"; echo "$?")" '0'
check "large downstream: complete structured result" \
  "$(jq -r --rawfile diff "$fixture_dir/diff" '
    .mr == 1 and .source_branch == "a" and .tips == ["b"] and
    .downstream[0].iid == 2 and (.threads | length) == 2 and
    .threads[0].triage == "reference" and
    .threads[0].source_mr == {iid: 2, branch: "b", target: "a", title: "B", commit: "abc123 downstream fix"} and
    .threads[0].reference_diff == $diff and
    (.threads[0].reference_tests | length) == 8 and
    ([.threads[0].reference_tests[] | .diff == $diff] | all) and
    [.threads[0].reference_tests[].path] == [range(1;9) | "test\(.)_test.go"] and
    .threads[1].triage == "fix locally" and
    (.table | contains("Reference from !2")) and (.table | contains("Fix locally"))
  ' "$fixture_dir/result.json")" 'true'
check "large downstream: test data exceeds argument limit" \
  "$(jq --argjson limit "$arg_limit" '[.threads[0].reference_tests[].diff | length] | add > $limit' "$fixture_dir/result.json")" 'true'

for lookup_failure in files commit diff test; do
  check "$lookup_failure lookup failure: main exits successfully" "$(main 1 >"$fixture_dir/failure.json"; echo "$?")" '0'
  check "$lookup_failure lookup failure: local fix with reason and no partial reference" \
    "$(jq -r '.threads[0] | .triage == "fix locally" and (.reason | length > 0) and (has("source_mr") | not) and (has("reference_diff") | not) and (has("reference_tests") | not)' "$fixture_dir/failure.json")" 'true'
done
unset lookup_failure

for scenario in no_threads no_downstream no_tests; do
  check "$scenario: main exits successfully" "$(main 1 >"$fixture_dir/empty.json"; echo "$?")" '0'
  case "$scenario" in
    no_threads) assertion='.threads == [] and .downstream == [] and .tips == []' ;;
    no_downstream) assertion='(.threads | length) == 2 and ([.threads[].triage == "fix locally"] | all)' ;;
    no_tests) assertion='.threads[0].triage == "reference" and .threads[0].reference_tests == []' ;;
  esac
  check "$scenario: structured output" "$(jq -r "$assertion" "$fixture_dir/empty.json")" 'true'
done
check "temporary files cleaned after success and failure" "$(find "$TMPDIR" -mindepth 1 -print)" ''

echo "stack-triage: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
