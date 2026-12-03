#!/usr/bin/env bash
# Rewrite absolutized GitLab upload URLs in an MR description back to the
# relative /uploads/<hash>/<file> form.
#
# Why: GitLab >= 17 serves markdown uploads only via the ID-based route
# (/-/project/<id>/uploads/...). The renderer generates that route from
# RELATIVE /uploads/... markdown automatically; an absolutized
# https://<host>/<namespace>/<project>/uploads/... URL hits the legacy
# path-based route, which hard-404s for new uploads by design
# (Projects::UploadsController#disallow_new_uploads!). This broke reign
# MRs !730-!733 and !739 on 2026-06-03 - the uploaded files were intact,
# only the URL form was wrong. Full background:
# .agents/skills/land/references/mr-uploads.md
#
# Usage:
#   fix-upload-urls.sh --check <MR_IID>   # exit 1 + list offenders, 0 if clean
#   fix-upload-urls.sh <MR_IID>           # rewrite and update the MR
#
# Used by /land step 7 (after any description update that embeds uploads)
# and by auto-stack Gate 7g; safe to run manually on historical MRs.
# Assumes same-project uploads (true for the screenshot flows:
# screenshots are always uploaded to the project that owns the MR), so any
# absolute upload URL - legacy or /-/project/<id>/ form - normalizes to the
# canonical relative path.

set -euo pipefail

# Pure rewrite: stdin -> stdout. Anchored on `](` so only markdown
# image/link targets are touched - prose URLs pass through unchanged.
rewrite_upload_urls() {
  sed -E 's|\]\(https?://[^()[:space:]]*/uploads/|](/uploads/|g'
}

# List absolute upload URLs found on stdin, one per line (empty if clean).
list_absolute_upload_urls() {
  grep -oE '\]\(https?://[^()[:space:]]*/uploads/[^)[:space:]]*\)' \
    | sed -E 's/^\]\(//; s/\)$//' || true
}

main() {
  local check=0
  if [ "${1:-}" = "--check" ]; then check=1; shift; fi
  local mr_iid="${1:?usage: fix-upload-urls.sh [--check] <MR_IID>}"

  local desc offenders
  # glab api (not `mr view --json`): the --json flag is not supported by
  # every glab release, while the REST shape is stable. :id resolves to the
  # current repo's project.
  desc=$(glab api "projects/:id/merge_requests/$mr_iid" | jq -r '.description // empty')
  offenders=$(printf '%s' "$desc" | list_absolute_upload_urls)

  if [ -z "$offenders" ]; then
    echo "MR !$mr_iid: no absolute upload URLs"
    return 0
  fi

  if [ "$check" -eq 1 ]; then
    echo "MR !$mr_iid: absolute upload URLs found (these 404 for viewers):" >&2
    printf '%s\n' "$offenders" >&2
    return 1
  fi

  local n fixed
  n=$(printf '%s\n' "$offenders" | wc -l | tr -d ' ')
  fixed=$(printf '%s' "$desc" | rewrite_upload_urls)
  glab mr update "$mr_iid" --description "$fixed" >/dev/null
  echo "MR !$mr_iid: rewrote $n upload URL(s) to relative form"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  main "$@"
fi
