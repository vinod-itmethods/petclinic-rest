#!/usr/bin/env bash
set -euo pipefail

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
ssh_alias_prefixes="${GITLAB_SSH_ALIAS_PREFIXES:-ssh}"
glab_config_file="${GLAB_CONFIG_FILE:-${HOME}/.config/glab-cli/config.yml}"

is_ssh_alias_host() {
  local host="$1"
  local prefix
  IFS=',' read -ra prefixes <<<"$ssh_alias_prefixes"
  for prefix in "${prefixes[@]}"; do
    prefix="${prefix#.}"
    if [[ "$host" == "${prefix}."* ]]; then
      return 0
    fi
  done
  return 1
}

host_from_url() {
  local url="$1"
  case "$url" in
    http://*|https://*)
      printf '%s\n' "$url" | sed -E 's|^[a-z]+://([^/:]+).*|\1|'
      ;;
    *@*:*)
      printf '%s\n' "$url" | sed -E 's|.*@([^:/]+).*|\1|'
      ;;
    ssh://*)
      printf '%s\n' "$url" | sed -E 's|^ssh://([^@]+@)?([^/:]+).*|\2|'
      ;;
  esac
}

# Read the configured remote URLs straight from git config. `git remote
# get-url` applies url.<base>.insteadOf rewrites, and this repo's operators
# commonly map https://gitlab.itmethods.com/ onto the SSH alias. That rewrite
# turns the one remote that names the API host into an alias this resolver
# then discards.
remote_hosts() {
  { git config --get-regexp '^remote\..*\.url$' 2>/dev/null || true; } |
    while IFS=' ' read -r _ url; do
      host_from_url "$url"
    done | awk 'NF && !seen[$0]++'
}

# Parse the glab config into tab-separated records.
#
# Two record shapes are emitted:
#   default<TAB><host>                         from the top-level `host:` key
#   host<TAB><name><TAB><api_host><TAB><ssh_host>   one per entry under `hosts:`
#
# The parser measures indentation instead of matching a fixed number of
# spaces. glab writes host entries at 4 spaces and their keys at 8, while
# hand-written configs and this script's own fixtures use 2 and 4. A parser
# pinned to one of those shapes silently returns nothing for the other, and
# the caller then reports "unable to resolve GitLab API host" on a machine
# whose glab login is correct.
glab_config_records() {
  [ -f "$glab_config_file" ] || return 0
  awk '
    function flush() {
      if (name != "") { printf "host\t%s\t%s\t%s\n", name, api, ssh_host }
      name=""; api=""; ssh_host=""
    }
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    /^[^[:space:]]/ {
      flush()
      in_hosts=0
      host_indent=-1
      if ($0 ~ /^hosts:/) { in_hosts=1; next }
      if ($0 ~ /^host:[[:space:]]*/) {
        value=$0
        sub(/^host:[[:space:]]*/, "", value)
        gsub(/["'\'']/, "", value)
        if (value != "") { printf "default\t%s\n", value }
      }
      next
    }
    in_hosts {
      match($0, /^[[:space:]]*/)
      indent=RLENGTH
      key=substr($0, indent + 1)
      if (key ~ /^[^:[:space:]]+:[[:space:]]*$/) {
        if (host_indent < 0) { host_indent=indent }
        if (indent == host_indent) {
          flush()
          name=key
          sub(/:[[:space:]]*$/, "", name)
          gsub(/["'\'']/, "", name)
          next
        }
      }
      if (host_indent >= 0 && indent > host_indent) {
        if (key ~ /^api_host:/) {
          value=key
          sub(/^api_host:[[:space:]]*/, "", value)
          gsub(/["'\'']/, "", value)
          api=value
        } else if (key ~ /^ssh_host:/) {
          value=key
          sub(/^ssh_host:[[:space:]]*/, "", value)
          gsub(/["'\'']/, "", value)
          ssh_host=value
        }
      }
      next
    }
    END { flush() }
  ' "$glab_config_file"
}

# Emit every candidate API host, best first. Order matters twice over. A
# laptop logged in to both gitlab.com and a self-hosted instance must not
# resolve to gitlab.com just because it sorts first in the config file. And
# this checkout's own remote outranks whatever host glab defaults to: a worker
# Pod keeps glab's built-in `host: gitlab.com` default while the harness logs
# in to the self-hosted instance, and gitlab.com answers /api/v4/version for
# anyone, so a default-first order validates the wrong instance and every call
# comes back 404.
candidate_hosts() {
  local records default_host remote
  records="$(glab_config_records)"
  default_host="$(printf '%s\n' "$records" |
    awk -F'\t' '$1 == "default" { print $2; exit }')"

  # 1. The entry a git remote points at. glab maps a remote to an instance
  #    through ssh_host, so an SSH-alias remote still resolves to the API host.
  while IFS= read -r remote; do
    printf '%s\n' "$records" | awk -F'\t' -v want="$remote" \
      '$1 == "host" && ($4 == want || $2 == want) { print ($3 != "" ? $3 : $2); exit }'
  done < <(remote_hosts)

  # 2. The host glab itself defaults to, resolved through its api_host.
  if [ -n "$default_host" ]; then
    printf '%s\n' "$records" | awk -F'\t' -v want="$default_host" \
      '$1 == "host" && $2 == want { print ($3 != "" ? $3 : $2); exit }'
    printf '%s\n' "$default_host"
  fi

  # 3. Every remaining configured host.
  printf '%s\n' "$records" |
    awk -F'\t' '$1 == "host" { print ($3 != "" ? $3 : $2) }'

  # 4. Plain remote hosts, for a checkout with no glab login at all.
  remote_hosts
}

validate_host() {
  local host="$1"
  local code
  if [ "${GITLAB_API_VALIDATE:-1}" = "0" ]; then
    return 0
  fi
  code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "https://${host}/api/v4/version" 2>/dev/null || true)"
  case "$code" in
    2*|3*|401) return 0 ;;
    *) return 1 ;;
  esac
}

choose_host() {
  local host
  if [ -n "${GITLAB_API_HOST:-}" ]; then
    if validate_host "$GITLAB_API_HOST"; then
      printf '%s\n' "$GITLAB_API_HOST"
      return 0
    fi
  fi

  while IFS= read -r host; do
    if ! is_ssh_alias_host "$host" && validate_host "$host"; then
      printf '%s\n' "$host"
      return 0
    fi
  done < <(candidate_hosts | awk 'NF && !seen[$0]++')

  return 1
}

self_test() {
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  (
    cd "$tmp"
    git init -q
    git remote add origin git@ssh.gitlab.itmethods.com:engineering/reign.git
    GITLAB_API_HOST=gitlab.override.example GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.override.example
  )

  mkdir -p "$tmp/glab"
  cat >"$tmp/glab/config.yml" <<'YAML'
hosts:
  gitlab.itmethods.com:
    token: redacted
    api_host: gitlab.itmethods.com
YAML
  (
    cd "$tmp"
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/glab/config.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )

  cat >"$tmp/glab/ssh-alias-config.yml" <<'YAML'
hosts:
  ssh.gitlab.itmethods.com:
    token: redacted
    api_host: gitlab.itmethods.com
YAML
  (
    cd "$tmp"
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/glab/ssh-alias-config.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )

  # Regression fixture: the shape `glab` actually writes. Host entries sit at
  # 4 spaces and their keys at 8, a top-level `host:` names the default, and
  # gitlab.com sorts first. The resolver must answer with the default host,
  # not the first one in the file.
  cat >"$tmp/glab/glab-native-config.yml" <<'YAML'
git_protocol: ssh
# Default GitLab hostname to use.
host: gitlab.itmethods.com
hosts:
    gitlab.com:
        # Configure host for API endpoint.
        api_host: gitlab.com
        token: redacted
    gitlab.itmethods.com:
        token: redacted
        api_host: gitlab.itmethods.com
        ssh_host: ssh.gitlab.itmethods.com
last_update_check_timestamp: "2026-08-14T10:38:52-04:00"
YAML
  (
    cd "$tmp"
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/glab/glab-native-config.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )

  # Same shape without a default host: the SSH-alias remote must still map to
  # the right instance through ssh_host.
  cat >"$tmp/glab/ssh-host-map-config.yml" <<'YAML'
hosts:
    gitlab.com:
        api_host: gitlab.com
        token: redacted
    gitlab.itmethods.com:
        token: redacted
        api_host: gitlab.itmethods.com
        ssh_host: ssh.gitlab.itmethods.com
YAML
  (
    cd "$tmp"
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/glab/ssh-host-map-config.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )

  # Worker Pod shape: the harness logs glab in to the self-hosted instance
  # and leaves glab's built-in gitlab.com default in place. This checkout's
  # remote decides, because gitlab.com validates for anyone and then answers
  # 404 for every project on it.
  cat >"$tmp/glab/worker-default-config.yml" <<'YAML'
git_protocol: ssh
host: gitlab.com
hosts:
    gitlab.com:
        api_host: gitlab.com
        token: redacted
    gitlab.itmethods.com:
        token: redacted
        api_host: gitlab.itmethods.com
        ssh_host: ssh.gitlab.itmethods.com
YAML
  (
    cd "$tmp"
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/glab/worker-default-config.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )

  (
    cd "$tmp"
    git remote add gitlab https://gitlab.itmethods.com/engineering/reign.git
    GITLAB_API_HOST= GLAB_CONFIG_FILE="$tmp/missing.yml" GITLAB_API_VALIDATE=0 "$script_path" | grep -qx gitlab.itmethods.com
  )
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit 0
fi

if ! choose_host; then
  echo "unable to resolve GitLab API host; set GITLAB_API_HOST or run: glab auth login --hostname <api-host>" >&2
  exit 1
fi
