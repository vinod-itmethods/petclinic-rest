#!/usr/bin/env bash
# release-gate.sh: stop a release when the SonarQube Cloud quality gate of a branch is not OK.
#
# Usage: scripts/release-gate.sh [--branch NAME] [--response-file FILE]
#
#   --branch NAME          Branch to check. Default: $SONAR_BRANCH, else master.
#   --response-file FILE   Read a saved API response instead of calling the API.
#                          Use it to test the script without a token.
#
# Environment:
#   SONAR_TOKEN        Token that can browse the project. Required, except with --response-file.
#   SONAR_HOST_URL     Default: https://sonarcloud.io
#   SONAR_PROJECT_KEY  Default: itm-projectx-vortex_petclinic-rest
#   SONAR_BRANCH       Default: master
#
# Exit status: 0 when the gate is OK, 1 when it is not OK, 2 for a usage or API error.
#
# The script never prints the token. curl reads it from stdin, not from its arguments.
# Do not add `set -x` to this script.
set -euo pipefail

sonar_host_url="${SONAR_HOST_URL:-https://sonarcloud.io}"
project_key="${SONAR_PROJECT_KEY:-itm-projectx-vortex_petclinic-rest}"
branch="${SONAR_BRANCH:-master}"
response_file=""

usage() {
  sed -n '2,17s/^# \{0,1\}//p' "$0"
}

error() {
  local message="$1"
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::error title=Release gate::${message}" >&2
  else
    echo "release-gate: ${message}" >&2
  fi
}

# Write the API response to the file in $1. Print the HTTP status code.
fetch_status() {
  local output_file="$1"
  printf 'header = "Authorization: Bearer %s"\n' "$SONAR_TOKEN" |
    curl --config - --silent --show-error --max-time 30 --get \
      --data-urlencode "projectKey=${project_key}" \
      --data-urlencode "branch=${branch}" \
      --output "$output_file" --write-out '%{http_code}' \
      "${sonar_host_url}/api/qualitygates/project_status"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --branch)
      branch="${2:?--branch needs a value}"
      shift 2
      ;;
    --response-file)
      response_file="${2:?--response-file needs a value}"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      error "unknown argument: $1"
      usage >&2
      exit 2
      ;;
  esac
done

dashboard_url="${sonar_host_url}/dashboard?id=${project_key}&branch=${branch}"

if [[ -n "$response_file" ]]; then
  if [[ ! -r "$response_file" ]]; then
    error "cannot read ${response_file}"
    exit 2
  fi
  body_file="$response_file"
else
  if [[ -z "${SONAR_TOKEN:-}" ]]; then
    error "SONAR_TOKEN is not set."
    exit 2
  fi
  # A token with other characters could break the curl configuration on stdin.
  if [[ ! "$SONAR_TOKEN" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    error "SONAR_TOKEN has unexpected characters."
    exit 2
  fi
  body_file="$(mktemp)"
  trap 'rm -f "$body_file"' EXIT
  if ! http_code="$(fetch_status "$body_file")"; then
    error "cannot read the quality gate from ${sonar_host_url}."
    exit 2
  fi
  if [[ "$http_code" != "200" ]]; then
    reason="$(jq -r '[.errors[]?.msg] | join("; ")' "$body_file" 2>/dev/null || true)"
    if [[ -z "$reason" && ( "$http_code" == "401" || "$http_code" == "403" ) ]]; then
      reason="Check that SONAR_TOKEN is valid and can browse the project."
    fi
    error "SonarQube Cloud answered HTTP ${http_code} for ${project_key} branch ${branch}. ${reason}"
    exit 2
  fi
fi

if ! status="$(jq -er '.projectStatus.status' "$body_file" 2>/dev/null)"; then
  error "the response has no quality gate status."
  exit 2
fi

echo "Quality gate of ${project_key}, branch ${branch}: ${status}"

if [[ "$status" == "OK" ]]; then
  exit 0
fi

echo "Conditions that are not OK:"
jq -r '.projectStatus.conditions[]?
  | select(.status != "OK")
  | "  - \(.metricKey): \(.actualValue // "no value"), fails when \(.comparator) \(.errorThreshold) (\(.status))"' \
  "$body_file"
error "the quality gate of branch ${branch} is ${status}, not OK. The release stops. See ${dashboard_url}"
exit 1
