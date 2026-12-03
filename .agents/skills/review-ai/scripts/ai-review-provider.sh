#!/usr/bin/env bash
# shellcheck shell=bash
# The provider and the model of every ai-review run the review-ai scripts
# make. review-mr.sh and ai-review-branch.sh source this file and call
# resolve_ai_review_provider before they start ai-review. It is the one
# place a script picks a vendor. It names no model of its own: a run whose
# configuration names none passes no --model, so ai-review applies its own
# default for the provider, and an unchanged deployment keeps the model it
# reviews on today.
#
# resolve_ai_review_provider takes the first of:
#
#   1. AI_REVIEW_PROVIDER, set by an operator or by Phase 2 of the skill.
#   2. REIGN_FACTORY_HARNESS_AI_BINARY, the AI CLI the supervisor dispatched the
#      worker with. For a review worker that is the workflow's
#      actions.review, else the target's agent, so whatever the workflow
#      names as the reviewer is also the provider of its ai-review call.
#      The binary may be a path; its basename is the provider.
#   3. The provider detect-credentials.sh finds a credential for, in the
#      order SKILL.md Phase 2 gives.
#
# The model is AI_REVIEW_MODEL when set, else REIGN_FACTORY_HARNESS_AI_MODEL when
# step 2 chose the provider, else empty.
#
# It sets AI_REVIEW_RESOLVED_PROVIDER, AI_REVIEW_RESOLVED_MODEL (empty for
# the ai-review default), AI_REVIEW_RESOLVED_SOURCE (what chose the
# provider, for the log), and AI_REVIEW_PROVIDER_ARGS, the --provider and
# optional --model words to pass. On a failure it prints the reason on
# stderr, sets AI_REVIEW_RESOLVE_ERROR to a REVIEW_RESULT error reason, and
# returns 1.
#
# Runs on macOS bash 3.2 and on Linux. Self-test: bash ai-review-provider.sh --self-test

ai_review_provider_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ai_review_is_provider reports whether ai-review has a provider of the
# given name.
ai_review_is_provider() {
  case "$1" in
  claude | codex) return 0 ;;
  *) return 1 ;;
  esac
}

# ai_review_provider_for_binary maps an AI CLI binary, a name or a path,
# to the ai-review provider of the same name.
ai_review_provider_for_binary() {
  local base
  base="$(basename "$1" | tr '[:upper:]' '[:lower:]')"
  ai_review_is_provider "$base" || return 1
  echo "$base"
}

# ai_review_provider_from_credentials reads detect-credentials.sh output
# on stdin and prints the provider of the first credential it names, in
# the Phase 2 priority order, with the credential after a space.
ai_review_provider_from_credentials() {
  awk -F= '
    { v[$1] = $2 }
    END {
      if (v["codex_auth_file_present"] == "yes") { print "codex auth-file"; exit }
      if (v["codex_api_key_env"] == "yes") { print "codex api-key-env"; exit }
      if (v["openai_api_key_keychain"] == "yes") { print "codex api-key-keychain"; exit }
      if (v["claude_oauth_keychain"] == "yes") { print "claude oauth-keychain"; exit }
      if (v["claude_oauth_env"] == "yes") { print "claude oauth-env"; exit }
      if (v["anthropic_api_key_keychain"] == "yes") { print "claude api-key-keychain"; exit }
      if (v["anthropic_api_key_env"] == "yes") { print "claude api-key-env"; exit }
    }'
}

resolve_ai_review_provider() {
  local provider="" model="" source="" detected

  AI_REVIEW_RESOLVED_PROVIDER=""
  AI_REVIEW_RESOLVED_MODEL=""
  AI_REVIEW_RESOLVED_SOURCE=""
  AI_REVIEW_RESOLVE_ERROR=""
  AI_REVIEW_PROVIDER_ARGS=()

  if [ -n "${AI_REVIEW_PROVIDER:-}" ]; then
    provider="$AI_REVIEW_PROVIDER"
    source="AI_REVIEW_PROVIDER"
  elif [ -n "${REIGN_FACTORY_HARNESS_AI_BINARY:-}" ]; then
    provider="$(ai_review_provider_for_binary "$REIGN_FACTORY_HARNESS_AI_BINARY")" || {
      echo "ai-review-provider: the worker's AI CLI $REIGN_FACTORY_HARNESS_AI_BINARY is not claude or codex; set AI_REVIEW_PROVIDER" >&2
      AI_REVIEW_RESOLVE_ERROR=ai_review_provider_unknown
      return 1
    }
    model="${REIGN_FACTORY_HARNESS_AI_MODEL:-}"
    source="worker agent"
  else
    detected="$(bash "$ai_review_provider_dir/detect-credentials.sh" 2>/dev/null | ai_review_provider_from_credentials)"
    if [ -z "$detected" ]; then
      echo "ai-review-provider: no Codex or Claude credential found, and neither AI_REVIEW_PROVIDER nor REIGN_FACTORY_HARNESS_AI_BINARY is set" >&2
      AI_REVIEW_RESOLVE_ERROR=no_credential
      return 1
    fi
    provider="${detected%% *}"
    source="detected ${detected#* }"
  fi

  if ! ai_review_is_provider "$provider"; then
    echo "ai-review-provider: provider $provider is not claude or codex" >&2
    AI_REVIEW_RESOLVE_ERROR=ai_review_provider_unknown
    return 1
  fi
  if [ -n "${AI_REVIEW_MODEL:-}" ]; then
    model="$AI_REVIEW_MODEL"
  fi

  AI_REVIEW_RESOLVED_PROVIDER="$provider"
  AI_REVIEW_RESOLVED_MODEL="$model"
  AI_REVIEW_RESOLVED_SOURCE="$source"
  AI_REVIEW_PROVIDER_ARGS=(--provider "$provider")
  if [ -n "$model" ]; then
    AI_REVIEW_PROVIDER_ARGS+=(--model "$model")
  fi
  return 0
}

# ai_review_provider_self_test drives the resolution order. Each case runs
# in a subshell with a clean set of the variables it reads. The model names
# are placeholders: the resolver passes a model through and never picks
# one. test-review-mr.sh drives the same function with real model ids.
ai_review_provider_self_test() {
  local tmp failed=0
  tmp="$(mktemp -d)"
  mkdir -p "$tmp/codex-home" "$tmp/home"
  : >"$tmp/codex-home/auth.json"

  # resolved NAME=value... runs the resolution with only the named
  # variables set and prints the provider, the model (none for the
  # ai-review default), how many words it passes, and the source, or
  # "error=<reason>".
  resolved() {
    (
      unset AI_REVIEW_PROVIDER AI_REVIEW_MODEL REIGN_FACTORY_HARNESS_AI_BINARY REIGN_FACTORY_HARNESS_AI_MODEL
      for kv in "$@"; do export "${kv?}"; done
      if resolve_ai_review_provider 2>/dev/null; then
        echo "$AI_REVIEW_RESOLVED_PROVIDER ${AI_REVIEW_RESOLVED_MODEL:-none} ${#AI_REVIEW_PROVIDER_ARGS[@]} ($AI_REVIEW_RESOLVED_SOURCE)"
      else
        echo "error=$AI_REVIEW_RESOLVE_ERROR"
      fi
    )
  }

  check() {
    if [ "$2" = "$3" ]; then
      return 0
    fi
    echo "self-test: $1: want '$3', got '$2'" >&2
    failed=1
  }

  check "a review worker passes its agent's provider and model" \
    "$(resolved REIGN_FACTORY_HARNESS_AI_BINARY=claude REIGN_FACTORY_HARNESS_AI_MODEL=model-a)" \
    "claude model-a 4 (worker agent)"
  check "a review worker whose agent names no model passes no model" \
    "$(resolved REIGN_FACTORY_HARNESS_AI_BINARY=codex REIGN_FACTORY_HARNESS_AI_MODEL=)" \
    "codex none 2 (worker agent)"
  check "a worker binary given as a path" \
    "$(resolved REIGN_FACTORY_HARNESS_AI_BINARY=/usr/local/bin/codex)" \
    "codex none 2 (worker agent)"
  check "an explicit provider wins over the worker agent and drops its model" \
    "$(resolved AI_REVIEW_PROVIDER=claude REIGN_FACTORY_HARNESS_AI_BINARY=codex REIGN_FACTORY_HARNESS_AI_MODEL=model-a)" \
    "claude none 2 (AI_REVIEW_PROVIDER)"
  check "an explicit model wins over the worker model" \
    "$(resolved AI_REVIEW_MODEL=model-b REIGN_FACTORY_HARNESS_AI_BINARY=claude REIGN_FACTORY_HARNESS_AI_MODEL=model-a)" \
    "claude model-b 4 (worker agent)"
  check "a worker CLI that is not an ai-review provider" \
    "$(resolved REIGN_FACTORY_HARNESS_AI_BINARY=copilot)" "error=ai_review_provider_unknown"
  check "an explicit provider ai-review does not have" \
    "$(resolved AI_REVIEW_PROVIDER=gemini)" "error=ai_review_provider_unknown"
  check "nothing set on a machine with a Codex auth file" \
    "$(resolved HOME="$tmp/home" CODEX_HOME="$tmp/codex-home")" \
    "codex none 2 (detected auth-file)"

  # The detection order, read from canned detect-credentials.sh output.
  check "a Claude subscription token alone" \
    "$(printf 'codex_auth_file_present=no\ncodex_api_key_env=no\nopenai_api_key_keychain=absent\nclaude_oauth_keychain=absent\nclaude_oauth_env=yes\n' |
      ai_review_provider_from_credentials)" "claude oauth-env"
  check "an Anthropic key in the Keychain alone" \
    "$(printf 'codex_auth_file_present=no\ncodex_api_key_env=no\nopenai_api_key_keychain=no\nclaude_oauth_keychain=no\nclaude_oauth_env=no\nanthropic_api_key_keychain=yes\n' |
      ai_review_provider_from_credentials)" "claude api-key-keychain"
  check "Codex before Claude" \
    "$(printf 'codex_auth_file_present=no\ncodex_api_key_env=yes\nclaude_oauth_env=yes\n' |
      ai_review_provider_from_credentials)" "codex api-key-env"
  check "OPENAI_API_KEY alone resolves nothing" \
    "$(printf 'codex_auth_file_present=no\nopenai_api_key_env=yes\n' | ai_review_provider_from_credentials)" ""

  rm -rf "$tmp"
  [ "$failed" -eq 0 ] || return 1
  echo "ai-review-provider self-test passed"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
  --self-test)
    ai_review_provider_self_test
    exit $?
    ;;
  *)
    echo "usage: ai-review-provider.sh --self-test (source it to resolve a provider)" >&2
    exit 2
    ;;
  esac
fi
