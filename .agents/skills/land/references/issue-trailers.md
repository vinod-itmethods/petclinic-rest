# Select issue trailers

Use this before a commit in `/land`, `/review-mr`, or `/fix-ci`. Resolve each
linked issue separately; an MR can finish one issue while delivering part of
another. Canonical policy is `AGENTS.md` § Commit Trailers.

For an existing MR, read its description and all its commit messages (not just
the latest fix), using the MR's actual target branch:

```bash
set -euo pipefail
project_api=projects/engineering%2Freign
glab api "$project_api/merge_requests/$MR_IID" | jq -r .description
glab api --paginate "$project_api/merge_requests/$MR_IID/commits" | jq -r '.[].message'
```

Preserve the author's completion intent. `Part of #N` or `Part of <issue URL>`
means follow-up commits must also use `Part of`, even if the repair itself is
complete. Missing trailers are not evidence that acceptance is complete.
Read the issue's acceptance criteria and the MR description before choosing.
If they say evidence is still needed, choose `partial`. If existing sources
conflict, choose `partial` and flag any existing closing references for
correction before merge. Adding `Part of` cannot cancel an earlier `Closes`.
Do not rewrite published commits or change closure intent without authorization.

Save the existing commit messages to a temporary file and run the selector for
each linked issue with its full URL. Use the command's output verbatim as that
issue's trailer. It preserves any existing `Part of` reference, including short
references and `/work_items/` URLs, even if `complete` was requested by mistake:

```bash
history_file=$(mktemp)
glab api --paginate "$project_api/merge_requests/$MR_IID/commits" \
  | jq -r '.[].message' > "$history_file"
node .agents/skills/land/scripts/issue-trailer.mjs "$ISSUE_URL" "$history_file" partial
rm "$history_file"
```

Stop if the API read or selector fails; do not substitute an empty history.
For a new MR, use an empty temporary history file. Choose `complete` only when
this MR meets the issue's acceptance criteria; otherwise choose `partial`.
The selector emits `Closes <URL>` or `Part of <URL>`; it does not assess acceptance.
It accepts a GitLab issue URL and a GitHub issue URL
(`https://github.com/<owner>/<repository>/issues/<number>`).

Keep the MR description consistent with the trailers. Never add a closing
keyword for a partial issue in the description, including in a negative
sentence. GitLab closes from either the description or any merged commit.
`See:` remains banned: `Part of` explicitly records partial acceptance and is
the supported non-closing reference.

Regression check (no network or Dagger needed):

```bash
npx nx run agent-skills:test:issue-trailers
```
