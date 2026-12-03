#!/usr/bin/env bash
# Checks both paths of ensure-node-modules.sh: the fast exit when nx is
# already present, and the three npm attempts before it gives up.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/ensure-node-modules.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bash -n "$script"
git -C "$tmp" init --quiet

mkdir -p "$tmp/node_modules/.bin"
printf '#!/bin/sh\n' >"$tmp/node_modules/.bin/nx"
chmod +x "$tmp/node_modules/.bin/nx"
(cd "$tmp" && bash "$script") | grep -Fq "nx is present"
echo "  ok  an installed nx keeps npm out of the run"

rm -rf "$tmp/node_modules"
mkdir -p "$tmp/bin"
cat >"$tmp/bin/npm" <<'EOF'
#!/bin/sh
echo attempt >>"$COUNT"
exit 1
EOF
chmod +x "$tmp/bin/npm"
export COUNT="$tmp/attempts"
: >"$COUNT"
if (cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$script" >/dev/null 2>&1); then
  echo "expected a non-zero exit when npm ci keeps failing" >&2
  exit 1
fi
[ "$(wc -l <"$COUNT")" -eq 3 ]
echo "  ok  a failing npm ci gets three attempts, then a non-zero exit"

echo "ensure-node-modules: 2 passed, 0 failed"
