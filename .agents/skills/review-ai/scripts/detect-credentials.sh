#!/usr/bin/env bash
# usage: detect-credentials.sh [--all]
#
# Prints which AI-review credentials this machine has, one key=value line
# per fact, for review-ai Phase 2. It reads no secret value: a Keychain
# entry counts as present when `security` finds it, and an environment
# credential when the variable is not empty. When the Codex auth file
# exists, the Keychain probe is skipped unless --all is given. Runs on
# macOS bash 3.2 and on Linux. Off macOS, or without `security`, every
# Keychain line prints `absent`.
set -euo pipefail

all=no
case "${1:-}" in
--all) all=yes ;;
"") ;;
*)
  echo "usage: detect-credentials.sh [--all]" >&2
  exit 2
  ;;
esac

yes_no() {
  if "$@"; then echo yes; else echo no; fi
}

set_in_env() {
  [ -n "${!1:-}" ]
}

codex_env() {
  set_in_env CODEX_API_KEY || set_in_env CODEX_ACCESS_TOKEN
}

keychain=absent
if [ "$(uname -s)" = Darwin ] && command -v security >/dev/null 2>&1; then
  keychain=present
fi

# keychain_line asks for the entry without -w, so the secret never
# reaches this process.
keychain_line() {
  if [ "$keychain" = absent ]; then
    echo absent
  elif security find-generic-password -a ai-review -s "$1" >/dev/null 2>&1; then
    echo yes
  else
    echo no
  fi
}

auth_file="${CODEX_HOME:-$HOME/.codex}/auth.json"
echo "codex_auth_file=$auth_file"
# -e follows a symlink, so a link to a real file counts and a dangling
# link does not, which matches what the Codex CLI can read.
present=no
if [ -e "$auth_file" ]; then
  present=yes
fi
echo "codex_auth_file_present=$present"

if [ "$present" = yes ] && [ "$all" = no ]; then
  echo "keychain_probe=skipped"
  exit 0
fi

echo "keychain=$keychain"
echo "codex_api_key_env=$(yes_no codex_env)"
echo "openai_api_key_env=$(yes_no set_in_env OPENAI_API_KEY)"
echo "openai_api_key_keychain=$(keychain_line openai-api-key)"
echo "claude_oauth_keychain=$(keychain_line claude-oauth-token)"
echo "claude_oauth_env=$(yes_no set_in_env CLAUDE_CODE_OAUTH_TOKEN)"
echo "anthropic_api_key_keychain=$(keychain_line anthropic-api-key)"
echo "anthropic_api_key_env=$(yes_no set_in_env ANTHROPIC_API_KEY)"
