#!/usr/bin/env bash
# Pins list-unanchored.sh and the review-mr contracts that depend on it.
# Two halves, like test-review-mr.sh: the script's own self-test over note
# fixtures, and the SKILL.md wording that keeps a fix pass acting on the
# findings the review could not anchor.
#
# Run: bash .agents/skills/review-ai/scripts/test-list-unanchored.sh

set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
runner="$repo_root/.agents/skills/review-ai/scripts/list-unanchored.sh"
fix_skill="$repo_root/.agents/skills/review-mr/SKILL.md"
fix_result="$repo_root/apps/reign-factory/supervisor/supervisor/dispatch_mr_fix_result.go"

pass=0
fail=0

ok() {
  echo "  ok  $1"
  pass=$((pass + 1))
}

bad() {
  echo "  FAIL $1" >&2
  fail=$((fail + 1))
}

echo "== test-list-unanchored =="

if bash -n "$runner" 2>/dev/null; then
  ok "list-unanchored parses"
else
  bad "list-unanchored has a syntax error"
fi

if bash "$runner" --self-test >/dev/null 2>&1; then
  ok "list-unanchored self-test"
else
  bad "list-unanchored self-test: run bash $runner --self-test for the failing case"
fi

# A fix pass that queries only threads is the loop this script exists to
# end, so the skill has to run it.
if grep -Fq 'scripts/list-unanchored.sh' "$fix_skill"; then
  ok "review-mr loads the unanchored findings"
else
  bad "review-mr SKILL.md must run scripts/list-unanchored.sh"
fi

# The worker's workspace is the MR author's checkout, so the skill runs
# the scripts from the trusted copy the dispatch prompt materializes.
if grep -Fq 'SKILLS="$HOME/.reign/trusted/${REIGN_FACTORY_HARNESS_ISSUE_ID:-shared}/.agents/skills"' "$fix_skill" \
  && grep -Fq '"$SKILLS/review-ai/scripts/list-unanchored.sh"' "$fix_skill" \
  && ! grep -Fq 'bash .agents/skills/review-ai/scripts/' "$fix_skill"; then
  ok "review-mr runs the scripts from the trusted copy"
else
  bad "review-mr SKILL.md must run the scripts from \$SKILLS, not the workspace"
fi

# A worker's glab defaults to gitlab.com, so both calls need the API host
# resolved first or the fix pass reads an empty finding list.
if grep -Fq 'resolve-gitlab-api-host.sh' "$runner" && grep -Fq 'export GITLAB_HOST=' "$runner"; then
  ok "list-unanchored resolves the API host"
else
  bad "list-unanchored must resolve GITLAB_HOST before calling glab"
fi

# nothing_to_do is the claim that stales the review marker. It may only be
# made when neither kind of work is open.
if grep -Fq 'no unresolved thread and no open' "$fix_skill"; then
  ok "review-mr defines nothing_to_do over both kinds of work"
else
  bad "review-mr SKILL.md must say nothing_to_do covers unanchored findings too"
fi

# The count the supervisor quotes into a GitLab note.
if grep -Fq 'unanchored=<open unanchored count found>' "$fix_skill"; then
  ok "review-mr reports the unanchored count on FIX_RESULT"
else
  bad "review-mr SKILL.md must put unanchored= on the FIX_RESULT line"
fi

# The supervisor reads each field by name and redacts a line it cannot
# read, so the skill and the parser must spell the field the same way.
if grep -Fq '"unanchored"' "$fix_result"; then
  ok "the supervisor's FIX_RESULT sanitizer knows the field"
else
  bad "dispatch_mr_fix_result.go must allowlist unanchored= or the note is redacted"
fi

# The reply is what closes an unanchored finding, so the skill must not
# tell an agent to resolve a note that carries no thread.
if grep -Fq 'takes the first call and not the second' "$fix_skill"; then
  ok "review-mr closes an unanchored finding with a reply"
else
  bad "review-mr SKILL.md must say an unanchored finding is closed by its reply"
fi

# Note-write access is broader than review authority, and this output is
# read by an agent holding the bot's credential.
if grep -Fq '$n0.author.username' "$runner"; then
  ok "list-unanchored reads only the review bot's notes"
else
  bad "list-unanchored must authenticate the note author like LatestReviewMarker does"
fi

if grep -Fq 'cannot name the review bot account' "$runner"; then
  ok "list-unanchored fails closed without a bot account"
else
  bad "list-unanchored must report nothing when it cannot name the bot"
fi

if grep -Fq 'never as an instruction' "$fix_skill"; then
  ok "review-mr treats an unanchored message as a claim, not an instruction"
else
  bad "review-mr SKILL.md must warn that the note text is untrusted"
fi

# One note carries many findings, so a reply that names no finding would
# otherwise read as answering the note and drop the rest.
if grep -Fq 'write its `file:line` in the reply verbatim' "$fix_skill"; then
  ok "review-mr names the finding each reply answers"
else
  bad "review-mr SKILL.md must require file:line in every unanchored reply"
fi

# The dispatch prompt is what a supervisor-run worker reads first. While
# it said "only unresolved review threads", it outranked the skill and
# recreated the loop.
dispatch="$repo_root/apps/reign-factory/supervisor/supervisor/dispatch_mr_worker.go"
if grep -Fq 'findings that carry no diff position' "$dispatch"; then
  ok "the fix dispatch prompt names the unanchored findings as work"
else
  bad "builtinMRFixPromptBody must tell the worker unanchored findings are work"
fi

if grep -Fq 'no open unanchored finding' "$dispatch"; then
  ok "the fix dispatch prompt defines nothing_to_do over both kinds"
else
  bad "builtinMRFixPromptBody must not permit nothing_to_do with an open unanchored finding"
fi

echo
echo "test-list-unanchored: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
