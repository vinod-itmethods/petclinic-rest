#!/usr/bin/env bash
# usage: check-gitlab-token.sh
#
# Finds the GitLab token an MR-mode review would use and proves it can read
# the project, for review-ai Phase 2 Step 3. The order is the one
# review-mr.sh uses: GITLAB_AI_REVIEW_TOKEN, the worker mount that
# REIGN_WORKER_GITLAB_TOKEN_FILE names, the glab login. The Keychain entry
# gitlab-token comes last, only on macOS, and only a hand-run review reads
# it. Prints one key=value line per fact and never prints the token. Runs
# on macOS bash 3.2 and on Linux. A missing glab, mount, or `security`
# prints `absent` and does not stop the script.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

host="${GITLAB_API_HOST:-}"
if [ -z "$host" ]; then
  host="$(bash "$script_dir/resolve-gitlab-api-host.sh" 2>/dev/null | head -1 | tr -d '[:space:]')" || host=""
fi
echo "gitlab_api_host=${host:-unresolved}"

glab=absent
command -v glab >/dev/null 2>&1 && glab=present
echo "glab=$glab"

mount="${REIGN_WORKER_GITLAB_TOKEN_FILE:-}"
mount_state=absent
if [ -n "$mount" ] && [ -r "$mount" ]; then
  mount_state=present
fi
echo "worker_token_mount=$mount_state"

keychain=absent
if [ "$(uname -s)" = Darwin ] && command -v security >/dev/null 2>&1; then
  keychain=present
fi
echo "keychain=$keychain"

# glab_token prints the token of the glab login for the host, the same two
# reads review-mr.sh makes.
glab_token() {
  local token
  [ "$glab" = present ] && [ -n "$host" ] || return 1
  token="$(glab config get token --host "$host" 2>/dev/null | tr -d '[:space:]')" || token=""
  if [ -z "$token" ]; then
    token="$(glab auth status --hostname "$host" -t 2>&1 |
      sed -nE 's/.*[Tt]oken: ([A-Za-z0-9_-]+).*/\1/p' | head -1)" || token=""
  fi
  [ -n "$token" ] || return 1
  printf '%s\n' "$token"
}

token_source="missing"
token=""
if [ -n "${GITLAB_AI_REVIEW_TOKEN:-}" ]; then
  token_source="env"
  token="$GITLAB_AI_REVIEW_TOKEN"
elif [ "$mount_state" = present ] && [ -n "$(tr -d '[:space:]' <"$mount")" ]; then
  token_source="mount"
  token="$(tr -d '[:space:]' <"$mount")"
elif token="$(glab_token)"; then
  token_source="glab"
elif [ "$keychain" = present ] &&
  security find-generic-password -a ai-review -s gitlab-token >/dev/null 2>&1; then
  token_source="keychain"
  token="$(security find-generic-password -a ai-review -s gitlab-token -w 2>/dev/null)" || token=""
fi
echo "gitlab_token_source=$token_source"

# project_path reads group/project out of the origin remote, the same way
# review-mr.sh does, and writes the slash as %2F.
project_path() {
  local remote
  remote="$(git config --get remote.origin.url 2>/dev/null)" || return 1
  remote="${remote%.git}"
  remote="${remote#*://}"
  remote="${remote#*@}"
  printf '%s\n' "$remote" | sed -E 's#^[^/:]+(:[0-9]+)?[:/]##; s#/#%2F#g'
}

valid=skipped
if [ -n "$token" ] && [ -n "$host" ] && [ "$glab" = present ]; then
  path="$(project_path)" || path=""
  if [ -n "$path" ]; then
    # The token goes in through the environment of one call, never argv.
    if GITLAB_TOKEN="$token" glab api --hostname "$host" "projects/$path" >/dev/null 2>&1; then
      valid=yes
    else
      valid=no
    fi
  fi
fi
echo "gitlab_token_valid=$valid"
