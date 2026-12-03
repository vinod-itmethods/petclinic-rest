#!/usr/bin/env bash
# github-gateway.sh — call a repository's GitHub REST API through its Reign
# Gateway route.
#
# Usage:
#   github-gateway.sh <METHOD> <path> [<JSON body file>]
#   github-gateway.sh --self-test
#
#   e.g. github-gateway.sh GET /repos/acme/widgets/pulls/42
#
# Prints the response body. Exits 0 on a 2xx answer; otherwise reports
# "github-gateway: HTTP <status>" on stderr and exits 1. Source the file
# for gateway_request and gateway_list, which set GATEWAY_STATUS, and for
# parse_pr_url and route_pr_url.
#
# A Factory worker holds no GitHub token (ADR-0049). Every call goes to the
# repository's Gateway route and carries the run's Gateway credential, and
# Gateway checks it against the run grant and adds the GitHub App token on
# the way out (ADR-0064, ADR-0065). There is no direct GitHub fallback. The
# calls are REST: `gh pr` sends GraphQL documents Gateway refuses.
#
# Required environment, which the worker runtime stamps:
#   REIGN_GATEWAY_CODE_HOST_API_URL  Gateway route of the repository's GitHub API
#   REIGN_WORKER_RUN_CREDENTIAL_FILE the run credential, read on every request
# Optional:
#   REIGN_GATEWAY_CA_FILE            PEM of a private Gateway CA; defaults to
#                                    the platform trust bundle when mounted

# GATEWAY_TRUST_BUNDLE is where the worker runtime mounts the CA bundle
# that verifies Gateway.
GATEWAY_TRUST_BUNDLE=/etc/reign/trust/ca-bundle.crt

# GATEWAY_MAX_PAGES bounds gateway_list at 5,000 items.
GATEWAY_MAX_PAGES=50

# gateway_ca_file prints the CA bundle that verifies Gateway, if any:
# REIGN_GATEWAY_CA_FILE, else the platform bundle when it is mounted.
gateway_ca_file() {
  if [ -n "${REIGN_GATEWAY_CA_FILE:-}" ]; then
    printf '%s\n' "$REIGN_GATEWAY_CA_FILE"
  elif [ -r "$GATEWAY_TRUST_BUNDLE" ]; then
    printf '%s\n' "$GATEWAY_TRUST_BUNDLE"
  fi
}

# gateway_request METHOD PATH [BODY_FILE] writes the response body to
# stdout and sets GATEWAY_STATUS to the HTTP status, 000 when no answer
# came. It succeeds on 2xx only; a caller that reads GATEWAY_STATUS
# redirects the body to a file rather than capturing it with $(...), whose
# subshell would keep the status. PATH is relative to the route and starts
# with /. The credential reaches curl on stdin as a config line, never in
# argv or the environment, and a redirect is not followed.
gateway_request() {
  local method="$1" path="$2" body="${3:-}" token out ca=() data=()
  GATEWAY_STATUS=000
  case "$path" in
  /*[[:space:]]* | //* | *://*) return 1 ;;
  /*) ;;
  *) return 1 ;;
  esac
  [ -n "${REIGN_GATEWAY_CODE_HOST_API_URL:-}" ] || return 1
  token="$(tr -d '[:space:]' 2>/dev/null <"${REIGN_WORKER_RUN_CREDENTIAL_FILE:-/dev/null}")" || return 1
  [ -n "$token" ] || return 1

  local cafile
  cafile="$(gateway_ca_file)"
  [ -n "$cafile" ] && ca=(--cacert "$cafile")
  [ -n "$body" ] && data=(-H 'Content-Type: application/json' --data-binary "@$body")

  out="$(mktemp)" || return 1
  GATEWAY_STATUS="$(
    printf 'header = "Authorization: Bearer %s"\n' "$token" |
      curl -sS --max-redirs 0 --config - -X "$method" ${ca[@]+"${ca[@]}"} \
        -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
        ${data[@]+"${data[@]}"} -o "$out" -w '%{http_code}' \
        "${REIGN_GATEWAY_CODE_HOST_API_URL%/}$path"
  )"
  [ -n "$GATEWAY_STATUS" ] || GATEWAY_STATUS=000
  cat "$out"
  rm -f "$out"
  case "$GATEWAY_STATUS" in
  2??) return 0 ;;
  esac
  return 1
}

# parse_pr_url sets REPOSITORY and PR_NUMBER from a pull request URL.
# shellcheck disable=SC2034 # both are the caller's.
parse_pr_url() {
  local re='^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([0-9]+)/?$'
  [[ "$1" =~ $re ]] || return 1
  local part
  for part in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; do
    [ "$part" != "." ] && [ "$part" != ".." ] || return 1
  done
  REPOSITORY="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
  PR_NUMBER="${BASH_REMATCH[3]}"
}

# route_pr_url URL is parse_pr_url for a pull request of the repository
# the worker's route serves, REIGN_CODE_HOST_REPOSITORY. GitHub names are
# case-insensitive.
route_pr_url() {
  parse_pr_url "$1" || return 1
  [ -n "${REIGN_CODE_HOST_REPOSITORY:-}" ] &&
    [ "$(printf '%s' "$REPOSITORY" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$REIGN_CODE_HOST_REPOSITORY" | tr '[:upper:]' '[:lower:]')" ]
}

# gateway_list PATH reads every page of a list endpoint and prints one
# JSON array, 100 items a page. A list longer than GATEWAY_MAX_PAGES pages
# fails rather than reads as complete.
gateway_list() {
  local sep='?' page=1 pages n files=()
  case "$1" in *\?*) sep='&' ;; esac
  pages="$(mktemp -d)" || return 1
  while [ "$page" -le "$GATEWAY_MAX_PAGES" ]; do
    gateway_request GET "$1${sep}per_page=100&page=$page" >"$pages/$page.json" &&
      n="$(jq 'if type == "array" then length else error("not a list") end' "$pages/$page.json")" || {
      rm -rf "$pages"
      return 1
    }
    files+=("$pages/$page.json")
    [ "$n" -lt 100 ] && break
    page=$((page + 1))
  done
  if [ "$page" -gt "$GATEWAY_MAX_PAGES" ]; then
    rm -rf "$pages"
    echo "github-gateway: $1 has more than $GATEWAY_MAX_PAGES pages" >&2
    return 1
  fi
  jq -s 'add // []' "${files[@]}"
  local status=$?
  rm -rf "$pages"
  return "$status"
}

gateway_self_test() {
  local tmp got pass=0 fail=0
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  check() {
    if [ "$2" = "$3" ]; then
      echo "  ok  $1"
      pass=$((pass + 1))
    else
      echo "  FAIL $1: got $2, want $3" >&2
      fail=$((fail + 1))
    fi
  }

  # The fake curl records its argv and stdin, writes CURL_BODY (or the
  # page CURL_PAGES/<page>.json) to -o, and prints CURL_STATUS as -w.
  mkdir -p "$tmp/bin"
  cat >"$tmp/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$CURL_ARGV"
cat >"$CURL_STDIN"
out=""; url=""; data=""
while [ "$#" -gt 0 ]; do
  case "$1" in
  -o) out="$2"; shift ;;
  --data-binary) data="$2"; shift ;;
  https://*) url="$1" ;;
  esac
  shift
done
[ -n "$data" ] && cp "${data#@}" "$CURL_SENT"
if [ -n "${CURL_PAGES:-}" ]; then
  page="${url##*page=}"
  cp "$CURL_PAGES/$page.json" "$out" 2>/dev/null || echo '[]' >"$out"
else
  printf '%s' "${CURL_BODY:-{\}}" >"$out"
fi
printf '%s' "${CURL_STATUS:-200}"
EOF
  chmod +x "$tmp/bin/curl"
  printf 'run-key-123\n' >"$tmp/token"

  run() {
    PATH="$tmp/bin:$PATH" CURL_ARGV="$tmp/argv" CURL_STDIN="$tmp/stdin" CURL_SENT="$tmp/sent" \
      REIGN_WORKER_RUN_CREDENTIAL_FILE="$tmp/token" REIGN_GATEWAY_CODE_HOST_API_URL="https://gw.example.com/r/7/" \
      REIGN_GATEWAY_CA_FILE="" "$@"
  }

  : >"$tmp/argv"
  got="$(CURL_BODY='{"number":42}' run gateway_request GET /repos/acme/widgets/pulls/42; echo " rc=$? status=$GATEWAY_STATUS")"
  check "a 2xx answer prints its body and succeeds" "$got" '{"number":42} rc=0 status=200'
  check "the credential stays out of argv" "$(grep -c run-key-123 "$tmp/argv")" "0"
  check "the credential goes to curl on stdin" "$(cat "$tmp/stdin")" 'header = "Authorization: Bearer run-key-123"'
  check "the request goes to the route" "$(grep -cFx 'https://gw.example.com/r/7/repos/acme/widgets/pulls/42' "$tmp/argv")" "1"
  check "a redirect is not followed" "$(grep -cFx -- '--max-redirs' "$tmp/argv")" "1"

  got="$(CURL_STATUS=422 CURL_BODY='{"message":"Validation Failed"}' run gateway_request POST /repos/acme/widgets/pulls; echo " rc=$?")"
  check "a 4xx answer prints its body and fails" "$got" '{"message":"Validation Failed"} rc=1'

  echo '{"title":"t"}' >"$tmp/body.json"
  run gateway_request POST /repos/acme/widgets/pulls "$tmp/body.json" >/dev/null
  check "a body file is sent as the request body" "$(cat "$tmp/sent")" '{"title":"t"}'

  : >"$tmp/argv"
  local p
  for p in https://evil.example.com/x //evil.example.com/x 'repos/acme' '/repos/a b'; do
    if run gateway_request GET "$p" >/dev/null; then
      check "path $p is refused" "sent" "refused"
    fi
  done
  check "a path off the route is never sent" "$(wc -l <"$tmp/argv" | tr -d ' ')" "0"

  got="$(PATH="$tmp/bin:$PATH" CURL_ARGV="$tmp/argv" CURL_STDIN="$tmp/stdin" \
    REIGN_WORKER_RUN_CREDENTIAL_FILE="$tmp/none" REIGN_GATEWAY_CODE_HOST_API_URL="https://gw.example.com/r/7" \
    gateway_request GET /repos/acme/widgets/pulls/42; echo "rc=$?")"
  check "no credential makes no call" "$got" "rc=1"

  mkdir -p "$tmp/pages"
  jq -n '[range(0; 100) | {id: .}]' >"$tmp/pages/1.json"
  jq -n '[{id: 100}]' >"$tmp/pages/2.json"
  got="$(CURL_PAGES="$tmp/pages" run gateway_list /repos/acme/widgets/pulls/42/comments | jq -c '[length, .[-1].id]')"
  check "gateway_list reads every page" "$got" "[101,100]"

  got="$(CURL_PAGES="$tmp/pages" run gateway_list '/repos/acme/widgets/pulls?state=open' >/dev/null; grep -c 'pulls?state=open&per_page=100&page=1' "$tmp/argv")"
  check "gateway_list extends an existing query" "$got" "1"

  got="$(GATEWAY_MAX_PAGES=1 CURL_PAGES="$tmp/pages" run gateway_list /repos/acme/widgets/pulls/42/comments 2>/dev/null; echo "rc=$?")"
  check "a list longer than the page bound fails" "$got" "rc=1"

  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets route_pr_url https://github.com/Acme/Widgets/pull/4 && echo "$REPOSITORY#$PR_NUMBER")"
  check "route_pr_url accepts the route's repository in any case" "$got" "Acme/Widgets#4"
  got="$(REIGN_CODE_HOST_REPOSITORY=acme/widgets route_pr_url https://github.com/acme/other/pull/4; echo "rc=$?")"
  check "route_pr_url refuses another repository" "$got" "rc=1"

  echo "github-gateway self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1:-}" in
  --self-test)
    gateway_self_test
    exit $?
    ;;
  GET | POST | PATCH | PUT | DELETE)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || {
      echo "usage: github-gateway.sh <METHOD> <path> [<JSON body file>]" >&2
      exit 2
    }
    gateway_request "$@" && exit 0
    echo "github-gateway: HTTP $GATEWAY_STATUS for $1 $2" >&2
    exit 1
    ;;
  *)
    echo "usage: github-gateway.sh <METHOD> <path> [<JSON body file>] | --self-test" >&2
    exit 2
    ;;
  esac
fi
