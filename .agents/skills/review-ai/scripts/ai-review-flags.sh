# shellcheck shell=bash
# The sandbox mode and exclude list every local ai-review run passes. review-mr.sh and
# ai-review-branch.sh source this file and resolve the sandbox after the provider.
# The provider and the model are not
# here: ai-review-provider.sh resolves them per run, from the environment,
# the worker's agent, or the credentials on the machine. A `!` entry
# re-includes a path an earlier entry excluded.
# shellcheck disable=SC2034 # the sourcing script reads it
AI_REVIEW_FLAGS=(
  --sandbox read-only
  --exclude .agents --exclude .beads --exclude .claude --exclude .codex
  --exclude .forge --exclude .superpowers --exclude .worktrees
  --exclude worktrees --exclude docs --exclude '!docs/governance.md'
)

resolve_ai_review_sandbox() {
  local provider="$AI_REVIEW_RESOLVED_PROVIDER" sandbox="${AI_REVIEW_SANDBOX:-read-only}"
  # Branch reviews accept a trailing provider override.
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --provider | -provider)
      [ "$#" -gt 1 ] || return 1
      provider="$2"; shift ;;
    --provider=* | -provider=*) provider="${1#*=}" ;;
    esac
    shift
  done
  if [ "$provider" = claude ]; then
    sandbox=read-only
  fi
  AI_REVIEW_FLAGS[1]="$sandbox"
}
