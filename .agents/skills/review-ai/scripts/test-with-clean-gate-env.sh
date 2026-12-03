#!/usr/bin/env bash
# Checks with-clean-gate-env.sh: the module download runs first with the
# caller's git config, the dispatch families then leave the wrapped
# environment, the two Dagger names stay, and the exit code passes through.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/with-clean-gate-env.sh"

bash -n "$script"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

# A stand-in go on PATH that logs its argv and environment instead of
# fetching anything, so the checks below stay independent of the network.
stand_in_bin="$workdir/bin"
mkdir -p "$stand_in_bin"
cat > "$stand_in_bin/go" <<'STANDIN'
#!/usr/bin/env bash
{
  printf 'argv: %s\n' "$*"
  env | sort
  printf -- '---\n'
} >> "$GO_STAND_IN_LOG"
exit "${GO_STAND_IN_EXIT:-0}"
STANDIN
chmod +x "$stand_in_bin/go"
export PATH="$stand_in_bin:$PATH"
# A laptop's mise shell may already export GOPRIVATE. The checks below tell
# the wrapper's own scoped GOPRIVATE apart from the caller's.
unset GOPRIVATE

no_private_repo="$workdir/no-private"
mkdir -p "$no_private_repo"
git init -q "$no_private_repo"
cat > "$no_private_repo/go.mod" <<'EOF'
module example.com/no-private

go 1.22
EOF

private_repo="$workdir/private"
mkdir -p "$private_repo"
git init -q "$private_repo"
cat > "$private_repo/go.mod" <<'EOF'
module example.com/private

go 1.22

require (
	gitlab.itmethods.com/engineering/modules/go/ratelimit v0.1.0
)

replace (
	gitlab.itmethods.com/engineering/modules/go/pagination v0.1.0 => ../pagination
)

exclude gitlab.itmethods.com/engineering/modules/go/logging-core v0.0.9

exclude (
	gitlab.itmethods.com/engineering/modules/go/logging-otel v0.0.1
)
EOF

single_line_repo="$workdir/single-line"
mkdir -p "$single_line_repo"
git init -q "$single_line_repo"
cat > "$single_line_repo/go.mod" <<'EOF'
module example.com/single-line

go 1.22

require gitlab.itmethods.com/engineering/modules/go/config v0.2.0
EOF

scrubbed="REIGN_FACTORY_AGENT REIGN_FACTORY_HARNESS_ISSUE_ID REIGN_SUPERVISOR_API_URL
OTEL_EXPORTER_OTLP_ENDPOINT GIT_SSH_COMMAND AI_REVIEW_SANDBOX AI_REVIEW_PROVIDER"
kept="REIGN_DAGGER_DOCKER_HOST REIGN_DAGGER_SSH_AUTH_SOCK"

for name in $scrubbed $kept; do
  export "${name}=stand-in"
done
# The git block of a worker Pod: safe.directory, then the url rewrite.
export GIT_CONFIG_COUNT=2 \
  GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/stand-in/workspace \
  GIT_CONFIG_KEY_1=url.ssh://git@example.invalid/.insteadOf GIT_CONFIG_VALUE_1=https://example.invalid/

# The scrub checks run from the no-private repo, so the download step
# makes no network call and the stand-in go stays unused.
no_private_log="$workdir/no-private-calls.log"
export GO_STAND_IN_LOG="$no_private_log"
seen="$(cd "$no_private_repo" && bash "$script" env)"

for name in $scrubbed; do
  if printf '%s\n' "$seen" | grep -q "^${name}="; then
    echo "expected ${name} to leave the wrapped environment" >&2
    exit 1
  fi
done
echo "  ok  the dispatch families leave the wrapped environment"

git_block="$(printf '%s\n' "$seen" | grep '^GIT_CONFIG_' | sort)"
expected_block="GIT_CONFIG_COUNT=1
GIT_CONFIG_KEY_0=safe.directory
GIT_CONFIG_VALUE_0=/stand-in/workspace"
if [ "$git_block" != "$expected_block" ]; then
  echo "expected only the safe.directory entry to survive, got:" >&2
  printf '%s\n' "$git_block" >&2
  exit 1
fi
echo "  ok  only the safe.directory entry of the git block survives"

for name in $kept; do
  if ! printf '%s\n' "$seen" | grep -q "^${name}="; then
    echo "expected ${name} to survive the scrub" >&2
    exit 1
  fi
done
echo "  ok  the two Dagger names survive the scrub"

code=0
(cd "$no_private_repo" && bash "$script" sh -c 'exit 7') || code=$?
if [ "$code" -ne 7 ]; then
  echo "expected the wrapped exit code 7, got ${code}" >&2
  exit 1
fi
echo "  ok  the wrapped command's exit code is returned"

# A private require downloads before the scrub, with the caller's git
# config intact and GOPRIVATE scoped to the download alone.
private_log="$workdir/private-calls.log"
export GO_STAND_IN_LOG="$private_log"
wrapped_env="$(cd "$private_repo" && bash "$script" env)"

# The argv names the require alone. The replace and exclude lines of the
# fixture have the same shape and stay out.
if ! grep -q '^argv: mod download gitlab\.itmethods\.com/engineering/modules/go/ratelimit@v0\.1\.0$' "$private_log"; then
  echo "expected the download argv in the call log, got:" >&2
  cat "$private_log" >&2
  exit 1
fi
for name in GIT_SSH_COMMAND GIT_CONFIG_KEY_1; do
  if ! grep -q "^${name}=" "$private_log"; then
    echo "expected ${name} present at download time" >&2
    exit 1
  fi
done
if ! grep -q '^GOPRIVATE=gitlab\.itmethods\.com$' "$private_log"; then
  echo "expected GOPRIVATE=gitlab.itmethods.com at download time" >&2
  exit 1
fi
if printf '%s\n' "$wrapped_env" | grep -qE '^(GOPRIVATE|GIT_SSH_COMMAND|GIT_CONFIG_KEY_1)='; then
  echo "expected GOPRIVATE and the scrubbed names to stay out of the wrapped command" >&2
  exit 1
fi
echo "  ok  a private require downloads first, with the caller's git config and GOPRIVATE scoped to the download"

# A one-line require downloads too.
single_line_log="$workdir/single-line-calls.log"
export GO_STAND_IN_LOG="$single_line_log"
(cd "$single_line_repo" && bash "$script" true)
if ! grep -q '^argv: mod download gitlab\.itmethods\.com/engineering/modules/go/config@v0\.2\.0$' "$single_line_log"; then
  echo "expected the one-line require in the download argv, got:" >&2
  cat "$single_line_log" >&2
  exit 1
fi
echo "  ok  a one-line require downloads too"

# A repo with no private require skips the download.
if [ -s "$no_private_log" ]; then
  echo "expected no private require to skip the download" >&2
  exit 1
fi
echo "  ok  a repo with no private require skips the download"

# A failed download stops the wrapper before the wrapped command runs.
fail_log="$workdir/fail-calls.log"
export GO_STAND_IN_LOG="$fail_log"
export GO_STAND_IN_EXIT=3
marker="$workdir/wrapped-ran"
code=0
(cd "$private_repo" && bash "$script" sh -c "touch '$marker'") || code=$?
unset GO_STAND_IN_EXIT
if [ "$code" -ne 3 ]; then
  echo "expected the wrapper to exit 3 on a failed download, got ${code}" >&2
  exit 1
fi
if [ -e "$marker" ]; then
  echo "expected the wrapped command not to run after a failed download" >&2
  exit 1
fi
echo "  ok  a failed download exits the wrapper before the wrapped command runs"

# A tracked go.mod deleted in the working tree does not stop the wrapper.
deleted_repo="$workdir/deleted"
mkdir -p "$deleted_repo/gone"
git init -q "$deleted_repo"
cp "$private_repo/go.mod" "$deleted_repo/gone/go.mod"
git -C "$deleted_repo" add gone/go.mod
git -C "$deleted_repo" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -m fixture
rm "$deleted_repo/gone/go.mod"
deleted_log="$workdir/deleted-calls.log"
export GO_STAND_IN_LOG="$deleted_log"
code=0
(cd "$deleted_repo" && bash "$script" sh -c 'exit 6') || code=$?
if [ "$code" -ne 6 ] || [ -s "$deleted_log" ]; then
  echo "expected a deleted go.mod to be skipped and the wrapped exit code 6, got ${code}" >&2
  exit 1
fi
echo "  ok  a tracked go.mod deleted in the working tree is skipped"

# Outside a git checkout the wrapper skips the download and still runs.
outside="$workdir/outside"
mkdir -p "$outside"
code=0
(cd "$outside" && GIT_CEILING_DIRECTORIES="$workdir" bash "$script" sh -c 'exit 5') || code=$?
if [ "$code" -ne 5 ]; then
  echo "expected the wrapped exit code 5 outside a git checkout, got ${code}" >&2
  exit 1
fi
echo "  ok  outside a git checkout the wrapper skips the download"

echo "with-clean-gate-env: 10 passed, 0 failed"
