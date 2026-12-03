# Attaching files to MRs (GitLab uploads)

How to upload a file (screenshot, log excerpt, diagram) to GitLab and embed it
in an MR description, MR note, or issue body — and the one rule that keeps the
embed from rendering as a broken image.

This is the canonical reference for upload mechanics. The `auto-stack` skill's
`references/frontend-screenshots.md` covers *what* to capture for frontend
stages and defers here for *how* to upload and embed.

## The hard rule: upload embeds stay relative

Embed the upload response's `markdown` field verbatim — shape
`![name](/uploads/<hash>/<file>)`. **Never rewrite the path into an absolute
URL.**

GitLab ≥ 17 serves markdown uploads only via the ID-based route
(`/-/project/<id>/uploads/<hash>/<file>`); the renderer rewrites relative
`/uploads/...` paths to it automatically. An absolutized
`https://<host>/<namespace>/<project>/uploads/<hash>/<file>` URL hits the
legacy path-based route, which hard-404s for all new uploads by design
(`Projects::UploadsController#disallow_new_uploads!`) — the image renders as
broken for every viewer even though the file exists. This broke reign MRs
!730–!733 and !739 on 2026-06-03.

- Custom alt text is fine: `![credentials-before](/uploads/<hash>/credentials.png)` ✅
- Prefixing the host/project is not: `![x](https://gitlab.itmethods.com/engineering/reign/uploads/<hash>/x.png)` ❌ → 404
- If an absolute URL is genuinely needed (linking from outside GitLab), build it
  from the response's `full_path` field, which uses the ID-based route:
  `"https://$HOST$(jq -r '.full_path' <<<"$UPLOAD_JSON")"`

## Detect + fix absolutized URLs

`scripts/fix-upload-urls.sh [--check] <MR_IID>` detects absolute upload URLs
in an MR description and rewrites them in place back to relative form:

```bash
.agents/skills/land/scripts/fix-upload-urls.sh --check 745   # exit 1 + list offenders, 0 if clean
.agents/skills/land/scripts/fix-upload-urls.sh 745           # rewrite and update the MR
```

Run `--check` after any description update that embeds uploads. Auto-stack's
Gate 7g runs it automatically on every stage MR; it is also safe for manual
cleanup of historical MRs. Covered by `scripts/test-fix-upload-urls.sh`
(network-free).

## Upload mechanism (curl, not glab)

`glab api` does **not** support multipart file uploads. Its `--field` / `-F`
flags treat `@file` as a string-content reference, not a multipart form field,
so the GitLab uploads endpoint rejects it. `glab` has no native `upload` or
`attach` command either.

Use `curl` directly, with the token glab already stores:

```bash
HOST=$(git remote get-url origin | sed -E 's|.*@([^:/]+).*|\1|; s|https://||; s|/.*||')

# Token resolution, in priority order:
#   1. REIGN_WORKER_GITLAB_TOKEN_FILE (a worker pod mounts the token there)
#   2. GITLAB_TOKEN env var (common in CI; most portable)
#   3. glab's stored token, parsed from its YAML config
#   4. No token → skip upload, post an MR comment noting "upload skipped: no token"
TOKEN=""
if [ -n "${REIGN_WORKER_GITLAB_TOKEN_FILE:-}" ] && [ -r "$REIGN_WORKER_GITLAB_TOKEN_FILE" ]; then
  TOKEN=$(tr -d '[:space:]' <"$REIGN_WORKER_GITLAB_TOKEN_FILE")
fi
[ -n "$TOKEN" ] || TOKEN="${GITLAB_TOKEN:-}"
if [ -z "$TOKEN" ]; then
  CONFIG="$HOME/Library/Application Support/glab-cli/config.yml"
  [ -f "$CONFIG" ] || CONFIG="$HOME/.config/glab-cli/config.yml"
  if [ -f "$CONFIG" ]; then
    # glab's config.yml has a stable shape:
    #   hosts:
    #       <host>:
    #           token: <value>
    # Parse with awk — no yq/python dependency. Track when we're inside the
    # per-host block (4-space indent for host, 8-space for fields) and grab
    # the `token:` line within it.
    TOKEN=$(awk -v host="$HOST" '
      $0 ~ "^    "host":$" { in_host=1; next }
      in_host && /^    [^[:space:]]/ { in_host=0 }
      in_host && /^[[:space:]]+token:/ {
        sub(/^[[:space:]]+token:[[:space:]]*/, "")
        print; exit
      }
    ' "$CONFIG")
  fi
fi

if [ -z "$TOKEN" ]; then
  glab mr note "$MR_IID" --message "Upload skipped: no GitLab token available (no token file, \$GITLAB_TOKEN env var, or glab config token for $HOST)."
  exit 0
fi

PROJECT_ID=$(glab api "projects/:fullpath" | jq -r '.id')

UPLOAD_JSON=$(curl -sS -X POST \
  -H "PRIVATE-TOKEN: $TOKEN" \
  -F "file=@dist/screenshots/stage-1/hero.png" \
  "https://$HOST/api/v4/projects/$PROJECT_ID/uploads")

UPLOAD_MARKDOWN=$(echo "$UPLOAD_JSON" | jq -r '.markdown')
```

`UPLOAD_MARKDOWN` is what GitLab returns for embedding — shape is
`![name](/uploads/<hash>/name.png)`. Embed it anywhere markdown is rendered
(MR description, MR notes, issue bodies) — verbatim, per the hard rule above.

**Why awk over yq or Python+yaml**: yq and PyYAML are optional dependencies
that aren't guaranteed to be present in fresh worktrees or CI runners
(verified: PyYAML is NOT installed in the default macOS Python 3). glab's
config YAML has a stable, simple shape (flat key-value under
`hosts.<host>.token`), so a tiny awk state machine parses it reliably without
any external dependency. Fallback failure mode (post comment, continue) is
intentional: attachments are best-effort, never a gate.

## Embedding

### MR description (preferred for primary content)

```bash
CURRENT_DESC=$(glab mr view <MR_IID> --json | jq -r '.description')
NEW_DESC="${CURRENT_DESC}

## Screenshots

${UPLOAD_MARKDOWN}
"
glab mr update <MR_IID> --description "$NEW_DESC"
```

### MR comment (for supplementary content)

Less visible than the description but avoids bloating the top of the MR:

```bash
glab mr note <MR_IID> --message "### Dark mode
${UPLOAD_MARKDOWN_DARK}

### Mobile
${UPLOAD_MARKDOWN_MOBILE}
"
```

`glab mr note --message` accepts markdown, so the embedded image reference
renders fine in the thread.
