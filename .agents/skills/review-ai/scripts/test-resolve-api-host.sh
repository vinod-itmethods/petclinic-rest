#!/usr/bin/env bash
# Test fixture for the GitLab API-host resolution chain documented in
# review-ai/references/mr-mode-internals.md "MR mode prerequisites". The chain itself is inlined
# in SKILL.md so AI agents reading the skill can execute it without
# sourcing a separate file; this script duplicates it under controlled
# inputs so we can assert the priority order.
#
# When SKILL.md changes, update `resolve_api_host` below to match
# verbatim. Drift will manifest as a real-world regression that the
# test catches the next time someone runs it.
#
# Run:  bash .agents/skills/review-ai/scripts/test-resolve-api-host.sh

set -uo pipefail

# Chain — keep in sync with .agents/skills/review-ai/SKILL.md
resolve_api_host() {
  local GITLAB_API_HOST="${GITLAB_API_HOST:-}"
  if [ -z "${GITLAB_API_HOST}" ] && [ -r "${HOME}/.config/glab-cli/config.yml" ]; then
    GITLAB_API_HOST=$(awk '
      /^hosts:/{in_hosts=1; next}
      in_hosts && /^[a-zA-Z]/{in_hosts=0}
      in_hosts && /^    api_host:/{print $2; exit}
    ' "${HOME}/.config/glab-cli/config.yml")
  fi
  if [ -z "${GITLAB_API_HOST}" ]; then
    local remote host
    for remote in $(git remote); do
      host=$(git remote get-url "${remote}" | sed -E 's|.*@([^:/]+).*|\1|; s|https?://([^/]+).*|\1|')
      case "${host}" in
        ssh.*|"") continue ;;
        *) GITLAB_API_HOST="${host}"; break ;;
      esac
    done
  fi
  if [ -z "${GITLAB_API_HOST}" ]; then
    echo "ERROR: cannot resolve GitLab API host" >&2
    return 1
  fi
  echo "${GITLAB_API_HOST}"
}

pass=0
fail=0

assert_resolves_to() {
  local want="$1" got="$2" name="$3"
  if [ "${got}" = "${want}" ]; then
    echo "  ok  ${name} -> ${got}"
    pass=$((pass+1))
  else
    echo "  FAIL ${name}: want=${want} got=${got}" >&2
    fail=$((fail+1))
  fi
}

assert_fails() {
  local got_rc="$1" name="$2"
  if [ "${got_rc}" -ne 0 ]; then
    echo "  ok  ${name} -> exit ${got_rc}"
    pass=$((pass+1))
  else
    echo "  FAIL ${name}: expected non-zero exit, got 0" >&2
    fail=$((fail+1))
  fi
}

# Sandbox: each case gets its own tmpdir acting as $HOME with a fake repo.
run_case() {
  local name="$1"; shift
  local glab_cfg="$1"; shift     # path to seed config.yml, or empty
  local env_override="$1"; shift # GITLAB_API_HOST env to pre-set, or empty
  local expect="$1"; shift       # expected host, or "_fail" for non-zero
  local remotes_setup="$1"; shift # bash snippet to seed git remotes

  local tmp
  tmp=$(mktemp -d)
  trap 'rm -rf "${tmp}"' RETURN
  HOME="${tmp}" git init -q "${tmp}/repo"
  ( cd "${tmp}/repo" && eval "${remotes_setup}" )
  if [ -n "${glab_cfg}" ]; then
    mkdir -p "${tmp}/.config/glab-cli"
    printf '%s\n' "${glab_cfg}" > "${tmp}/.config/glab-cli/config.yml"
  fi

  local got rc
  got=$(
    cd "${tmp}/repo" && HOME="${tmp}" GITLAB_API_HOST="${env_override}" resolve_api_host
  )
  rc=$?

  if [ "${expect}" = "_fail" ]; then
    assert_fails "${rc}" "${name}"
  else
    assert_resolves_to "${expect}" "${got}" "${name}"
  fi
}

echo "== test-resolve-api-host =="

# 1. Env override wins over everything.
run_case "env override wins" \
  "" "override.example.com" "override.example.com" \
  'git remote add origin git@ssh.gitlab.itmethods.com:engineering/reign.git'

# 2. glab YAML wins when env empty.
run_case "glab config api_host used" \
  "$(printf 'hosts:\n  gitlab.itmethods.com:\n    api_host: gitlab.itmethods.com\n    token: glpat-redacted\n')" \
  "" "gitlab.itmethods.com" \
  'git remote add origin git@ssh.gitlab.itmethods.com:engineering/reign.git'

# 3. Git remote walk picks non-SSH alias when no glab config.
run_case "remote walk skips ssh.* alias" \
  "" "" "gitlab.itmethods.com" \
  'git remote add origin git@ssh.gitlab.itmethods.com:engineering/reign.git
   git remote add gitlab git@gitlab.itmethods.com:engineering/reign.git'

# 4. Only SSH alias present -> fail loudly.
run_case "only ssh alias -> fail" \
  "" "" "_fail" \
  'git remote add origin git@ssh.gitlab.itmethods.com:engineering/reign.git'

# 5. No remotes and no config -> fail.
run_case "no remotes -> fail" \
  "" "" "_fail" \
  ':'

# 6. HTTPS-style remote URL extracts correctly.
run_case "https remote extracts host" \
  "" "" "gitlab.example.com" \
  'git remote add origin https://gitlab.example.com/group/repo.git'

echo
echo "passed=${pass} failed=${fail}"
[ "${fail}" -eq 0 ]
