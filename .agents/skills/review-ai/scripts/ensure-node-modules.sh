#!/usr/bin/env bash
# Installs the repository node_modules so the nx CLI can start.
# A fresh clone has none, and CI runs the same npm ci before every nx job.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if [ -x node_modules/.bin/nx ]; then
  echo "ensure-node-modules: nx is present, no install needed"
  exit 0
fi

for attempt in 1 2 3; do
  if npm ci --prefer-offline; then
    echo "ensure-node-modules: nx installed on attempt ${attempt}"
    exit 0
  fi
  if [ "${attempt}" -lt 3 ]; then
    sleep 5
  fi
done

echo "ensure-node-modules: npm ci failed three times, nx cannot start" >&2
exit 1
