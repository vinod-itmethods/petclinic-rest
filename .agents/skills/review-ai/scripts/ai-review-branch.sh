#!/usr/bin/env bash
# usage: ai-review-branch.sh code|security [ai-review flags...]
#
# Runs one branch-mode review of the diff file that REVIEW_DIFF names,
# with the provider and model ai-review-provider.sh resolves and the
# excludes in ai-review-flags.sh. REVIEW_SOURCE names the tree under
# review. This script, the flags, and the prompts run from the current
# checkout. The extra flags come last, so a later --provider or --model
# overrides the resolved one.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ai-review-flags.sh
. "$script_dir/ai-review-flags.sh"
# shellcheck source=ai-review-provider.sh
. "$script_dir/ai-review-provider.sh"
# shellcheck source=review-prompt.sh
. "$script_dir/review-prompt.sh"

case "${1:-}" in
code | security) kind="$1" ;;
*)
  echo "usage: ai-review-branch.sh code|security [ai-review flags...]" >&2
  exit 2
  ;;
esac
shift

: "${REVIEW_DIFF:?set REVIEW_DIFF to the diff file to review}"

resolve_ai_review_provider || exit 2
resolve_ai_review_sandbox "$@"
echo "ai-review-branch: provider=$AI_REVIEW_RESOLVED_PROVIDER model=${AI_REVIEW_RESOLVED_MODEL:-ai-review default} ($AI_REVIEW_RESOLVED_SOURCE)" >&2

source_args=()
if [ -n "${REVIEW_SOURCE:-}" ]; then
  source_args=(--source "$REVIEW_SOURCE")
fi

# The prompt goes beside the diff with the repository's toolchain facts in
# front of it, so the reviewer judges each file by the Go that applies.
prompt=".ai-review/$kind-review.md"
rendered="$(dirname "$REVIEW_DIFF")/$kind-review.rendered.md"
if render_review_prompt "$prompt" "$REVIEW_DIFF" "${REVIEW_SOURCE:-.}" >"$rendered"; then
  prompt="$rendered"
else
  echo "ai-review-branch: could not add the toolchain facts to $prompt; using it as is" >&2
fi

exec ai-review "$kind-review" \
  "${AI_REVIEW_PROVIDER_ARGS[@]}" \
  "${AI_REVIEW_FLAGS[@]}" ${source_args[@]+"${source_args[@]}"} \
  --prompt-file "$prompt" --diff "$REVIEW_DIFF" "$@"
