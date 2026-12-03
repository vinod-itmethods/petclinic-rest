#!/usr/bin/env bash
# Runs a command without the dispatch variables a supervisor stamps on a
# worker Pod and the review settings of the worker image, so a gate reads
# its own fixtures and not the dispatcher.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $(basename "$0") COMMAND [ARG...]" >&2
  exit 2
fi

# The scrub below removes the git rewrite, so fetch the private modules
# first, while the caller's git config still carries it.
# git ls-files skips ignored trees such as node_modules and nested worktrees.
# Outside a git checkout there is no go.mod list, so the download is skipped.
root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
modules=""
if [ -n "$root" ]; then
  # shellcheck disable=SC2016
  # A tracked go.mod can be deleted in the working tree, so read only files that exist.
  modules="$(cd "$root" && git ls-files -z --cached --others --exclude-standard -- 'go.mod' '*/go.mod' |
    while IFS= read -r -d '' file; do if [ -f "$file" ]; then printf '%s\0' "$file"; fi; done |
    xargs -0 awk '
      # Only require lines count: replace and exclude lines have the same shape.
      FNR == 1 { block = 0 }
      /^[[:space:]]*require[[:space:]]*\(/ { block = 1; next }
      block && /^[[:space:]]*\)/ { block = 0; next }
      { line = $0 }
      !block && !sub(/^[[:space:]]*require[[:space:]]+/, "", line) { next }
      line ~ /^[[:space:]]*gitlab[.]itmethods[.]com\/engineering\/modules\/[^[:space:]]+[[:space:]]+v/ {
        split(line, field)
        print field[1] "@" field[2]
      }
    ' | sort -u)"
fi
if [ -n "$modules" ] && command -v go >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  (cd "$root" && GOPRIVATE=gitlab.itmethods.com go mod download $modules)
fi

# A worker checkout is owned by root, so git needs its safe.directory
# entries after the scrub. They carry no credential.
safe_dirs=()
count="${GIT_CONFIG_COUNT:-0}"
case "$count" in '' | *[!0-9]*) count=0 ;; esac
for ((i = 0; i < count; i++)); do
  key="GIT_CONFIG_KEY_$i"
  value="GIT_CONFIG_VALUE_$i"
  if [ "${!key:-}" = safe.directory ]; then
    safe_dirs+=("${!value:-}")
  fi
done

for name in $(compgen -e); do
  case "$name" in
    # The nx Dagger executor reads these two, so they survive the scrub.
    REIGN_DAGGER_DOCKER_HOST | REIGN_DAGGER_SSH_AUTH_SOCK) ;;
    # The worker image sets AI_REVIEW_SANDBOX for real reviews. A gate pins
    # the review defaults, so it reads none of the AI_REVIEW_* settings.
    FORGE_* | REIGN_* | OTEL_* | GIT_CONFIG_* | GIT_SSH_COMMAND | AI_REVIEW_*) unset "$name" ;;
  esac
done

if [ "${#safe_dirs[@]}" -gt 0 ]; then
  export GIT_CONFIG_COUNT="${#safe_dirs[@]}"
  for i in "${!safe_dirs[@]}"; do
    export "GIT_CONFIG_KEY_$i=safe.directory" "GIT_CONFIG_VALUE_$i=${safe_dirs[$i]}"
  done
fi

exec "$@"
