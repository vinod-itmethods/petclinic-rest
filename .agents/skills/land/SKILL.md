---
name: land
description: Land completed work — run quality gates, commit atomically, push.
disable-model-invocation: false
---

## Current State

Gather this information by running these commands at the start of the workflow:

```bash
git branch --show-current
git diff --cached --stat
git diff --stat
git ls-files --others --exclude-standard
git status -sb
forge agent status
npx nx show projects --affected --json | jq -r 'join(",")'
```

## Pre-flight: Context Check

Print the context report below and proceed to the Land Workflow. The default is **non-interactive**: the report is informational, not a prompt. If the workspace looks genuinely wrong (e.g., off a feature branch, no issue claimed, many unstaged unrelated files), the workflow will still catch it at Step 1; the report is just the early-visibility version.

**Opt in to prompts** by passing `--interactive` in `$ARGUMENTS`. That adds the "Continue / Show diff / Stop" question below after the report. Use this when you're landing by hand and want a checkpoint.

**Gather and display:**

```
## Context Report

Branch:       <current branch>
Tracking:     <upstream branch, or "no upstream">
Ahead/behind: <N commits ahead, M behind>

### Uncommitted changes
Staged:       <file count, or "none">
Unstaged:     <file count, or "none">
Untracked:    <file count, or "none">

### Active work
Claimed issues: <list in-progress issue IDs + titles, or "none">
Branch issue:   <issue that matches the branch name, or "no match">

### Affected projects
<comma-separated list from nx show projects --affected>
```

After printing the report, proceed to step 1 of the Land Workflow.

**If `--interactive` was passed**, ask the operator first:

```
AskUserQuestion:
  question: "Continue landing, or clear/adjust first?"
  header: "Context Check"
  options:
    - label: "Continue — land this work"
      description: "Proceed with the land workflow using the state above"
    - label: "Show diff — I want to review changes first"
      description: "Print a summary diff, then ask again"
    - label: "Stop — I need to adjust"
      description: "Exit so I can stash, switch branches, or reorganize"
  multiSelect: false
```

If "Continue", proceed to step 1.
If "Show diff", run `git diff --stat` and `git diff --cached --stat`, then re-ask.
If "Stop", exit cleanly with no changes.

## Land Workflow

Work through these steps in order. Stop and report if any step fails. The
flow below shows only the points where a run branches; the numbered steps
carry the commands.

```dot
digraph land {
    "Land starts" [shape=doublecircle];
    "Can the changed files be scoped to the claimed issue?" [shape=diamond];
    "LAND_RESULT: status=scope_unclear" [shape=doublecircle];
    "Verify the issue: GitLab URL, epic, swr labels, weight" [shape=box];
    "Clean comments in the confirmed file scope" [shape=box];
    "Check documentation impact; record a decision per surface" [shape=box];
    "Do the selected Nx checks pass?" [shape=diamond];
    "LAND_RESULT: status=gate_failed" [shape=doublecircle];
    "Commit with the issue trailers" [shape=box];
    "Was --stack-name passed?" [shape=diamond];
    "glab stack sync" [shape=plaintext];
    "git pull --rebase && git push" [shape=plaintext];
    "Did the push or sync succeed?" [shape=diamond];
    "LAND_RESULT: status=push_failed" [shape=doublecircle];
    "Does an MR exist for this branch?" [shape=diamond];
    "Update the MR: title, description, gate milestone" [shape=box];
    "Create the MR with the gate milestone" [shape=box];
    "Apply and verify factory:auto" [shape=box];
    "Skill sred: label $MR_IID --apply" [shape=plaintext];
    "Did a project resolve?" [shape=diamond];
    "Append the SR&ED context section; sred=labelled" [shape=box];
    "Report sred=unresolved with paths.matched" [shape=box];
    "Is --time set, or the run interactive?" [shape=diamond];
    "/spend <duration> on the MR" [shape=plaintext];
    "Report time=unlogged" [shape=box];
    "Set the issue to implemented, clean up agents, write the handoff" [shape=box];
    "Does the user want /review-ai?" [shape=diamond];
    "Run /review-ai on the MR" [shape=box];
    "LAND_RESULT: status=landed" [shape=doublecircle];

    "Land starts" -> "Can the changed files be scoped to the claimed issue?";
    "Can the changed files be scoped to the claimed issue?" -> "LAND_RESULT: status=scope_unclear" [label="no"];
    "Can the changed files be scoped to the claimed issue?" -> "Verify the issue: GitLab URL, epic, swr labels, weight" [label="yes"];
    "Verify the issue: GitLab URL, epic, swr labels, weight" -> "Clean comments in the confirmed file scope";
    "Clean comments in the confirmed file scope" -> "Check documentation impact; record a decision per surface";
    "Check documentation impact; record a decision per surface" -> "Do the selected Nx checks pass?";
    "Do the selected Nx checks pass?" -> "LAND_RESULT: status=gate_failed" [label="no"];
    "Do the selected Nx checks pass?" -> "Commit with the issue trailers" [label="yes"];
    "Commit with the issue trailers" -> "Was --stack-name passed?";
    "Was --stack-name passed?" -> "glab stack sync" [label="yes"];
    "Was --stack-name passed?" -> "git pull --rebase && git push" [label="no"];
    "glab stack sync" -> "Did the push or sync succeed?";
    "git pull --rebase && git push" -> "Did the push or sync succeed?";
    "Did the push or sync succeed?" -> "LAND_RESULT: status=push_failed" [label="no"];
    "Did the push or sync succeed?" -> "Does an MR exist for this branch?" [label="yes"];
    "Does an MR exist for this branch?" -> "Update the MR: title, description, gate milestone" [label="yes"];
    "Does an MR exist for this branch?" -> "Create the MR with the gate milestone" [label="no"];
    "Update the MR: title, description, gate milestone" -> "Apply and verify factory:auto";
    "Create the MR with the gate milestone" -> "Apply and verify factory:auto";
    "Apply and verify factory:auto" -> "Skill sred: label $MR_IID --apply";
    "Skill sred: label $MR_IID --apply" -> "Did a project resolve?";
    "Did a project resolve?" -> "Append the SR&ED context section; sred=labelled" [label="yes"];
    "Did a project resolve?" -> "Report sred=unresolved with paths.matched" [label="no"];
    "Append the SR&ED context section; sred=labelled" -> "Is --time set, or the run interactive?";
    "Report sred=unresolved with paths.matched" -> "Is --time set, or the run interactive?";
    "Is --time set, or the run interactive?" -> "/spend <duration> on the MR" [label="yes"];
    "Is --time set, or the run interactive?" -> "Report time=unlogged" [label="no"];
    "/spend <duration> on the MR" -> "Set the issue to implemented, clean up agents, write the handoff";
    "Report time=unlogged" -> "Set the issue to implemented, clean up agents, write the handoff";
    "Set the issue to implemented, clean up agents, write the handoff" -> "Does the user want /review-ai?";
    "Does the user want /review-ai?" -> "Run /review-ai on the MR" [label="yes"];
    "Does the user want /review-ai?" -> "LAND_RESULT: status=landed" [label="no"];
    "Run /review-ai on the MR" -> "LAND_RESULT: status=landed";
}
```

### 1. Confirm scope

Parse `$ARGUMENTS` into flags and a positional token:

```bash
# Supported flags (all optional):
#   --target <branch>  MR target branch; defaults to the project's default branch.
#                      Required when landing a stacked-diff child MR (caller
#                      like /auto-stack always passes it).
#   --stack-name <name>
#                      Use GitLab CLI stacked diffs for push + MR sync. When
#                      omitted, behavior stays on the existing git push +
#                      glab mr create path.
#   --interactive      Opt in to prompts (Pre-flight Context Check, file-scope
#                      confirmation, time-tracking). Default is non-interactive.
#   --time <duration>  Time spent on this work (e.g., "1h30m"). When provided,
#                      step 8's time-tracking prompt is skipped.
# Remaining positional argument is the commit scope or issue ID to reference.
TARGET_BRANCH=""
STACK_NAME=""
INTERACTIVE=0
TIME_SPENT=""
POSITIONAL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --target)      TARGET_BRANCH="$2"; shift 2 ;;
    --stack-name)  STACK_NAME="$2"; shift 2 ;;
    --interactive) INTERACTIVE=1; shift ;;
    --time)        TIME_SPENT="$2"; shift 2 ;;
    *)             POSITIONAL="$1"; shift ;;
  esac
done
```

Scope rules:

- Treat `$POSITIONAL` as the commit scope or issue ID to reference.
- List all changed files (staged + unstaged). In `--interactive`, ask the user to confirm; otherwise, stage files under paths owned by the claimed issue (derived from the issue's acceptance criteria / file list). If ownership cannot be determined unambiguously, exit with `LAND_RESULT: status=scope_unclear` so the caller can decide.
- Documentation files that the documentation-impact check in step 3 changes are in scope. Stage them with the code they describe.
- Never use `git add -A` or `git add .` — stage only files relevant to the current change.
- Exclude auto-generated files unless they are intentional changes.

### 2. Verify GitLab traceability

Before running quality gates, check that the relevant issue(s) are native GitLab
issues with usable graph data. A roadmap issue without a GitLab URL, weight, and
CAP epic membership is invisible to time tracking, SR&ED reporting, and roadmap
progress.

```bash
ISSUE_JSON=$(forge issues show <id> -o json)
PROVIDER=$(printf '%s' "$ISSUE_JSON" | jq -r '.ID.Provider // ""')
test "$PROVIDER" = "gitlab"
ISSUE_URL=$(printf '%s' "$ISSUE_JSON" | jq -r '.URL // ""')
ISSUE_IID=$(echo "$ISSUE_URL" | grep -o '[0-9]*$')
printf '%s' "$ISSUE_JSON" \
  | jq '{url: .URL, weight: .Weight, labels: .Labels, links: .Links, children: .Children, comments: [.Comments[] | .Body], closing_mrs: .ClosingMergeRequests, related_mrs: .RelatedMergeRequests}'
```

If the issue should roll up to a CAP/gate, verify native GitLab epic membership:

```bash
forge issues epic show <cap-epic-iid> -o json | jq '.IssueChildren'
# If missing:
forge issues epic add-issue <cap-epic-iid> <id>
```

**Add SWR labels the issue lacks.** When the work implements a requirement
(the spec, the plan, or the affected code against
`requirements/traceability-matrix.md` names it), put its `swr:XXXX` labels
on the issue now:

```bash
forge issues update <id> --add-label "swr:1322" --add-label "sred:eligible"
```

Step 7 copies the issue's `swr:*` labels onto the MR; an issue without them
is invisible to time-by-requirement queries.

**Set the issue weight.** The GitLab roadmap progress bar weights issues
by the value of the `weight` field. Invoke `/weighting score $ISSUE_IID`
now — the skill dispatches an evaluator subagent that reads the issue,
the pending diff, and the parent CAP, then PUTs the Fibonacci score onto
the issue and posts the rationale as an issue note. See
`.agents/skills/weighting/SKILL.md` for the rubric. If
`/weighting` is unavailable (headless run), fall back to a default of
`weight=3` so the issue is at least weighted, and file a follow-up issue
to rescore.

Do not skip this step. The issue trailer in step 5 depends on `ISSUE_URL` being set.

### 3. Comment cleanup, documentation impact, and quality gates

Before running any quality gate, invoke [comment-cleanup](../comment-cleanup/SKILL.md)
with the file scope confirmed in step 1 and the resolved target branch (the
stacked parent when `--target` was passed, otherwise the default branch, `origin/HEAD`). Remove
narration and rationale comments while preserving documentation, constraints,
and markers according to that skill. Review its diff before continuing.

#### Documentation impact

After comment cleanup and before the gates, find the documentation that this
change makes stale or incomplete. Make the doc edits here, so that the same
gates check them.

1. Set the base to the resolved target branch:

   ```bash
   BASE_REF="origin/${TARGET_BRANCH:-$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD | sed 's|^origin/||')}"
   ```

2. Run the stale-reference scan:

   ```bash
   node .agents/skills/land/scripts/stale-doc-refs.mjs --base "$BASE_REF"
   ```

   The scan reads the working tree, so it includes uncommitted edits. It lists
   text that the change removed from code but that documentation still names:
   UI labels, label-like strings, environment variables, and CLI flags. Each
   `stale` entry gives the term, the code files that dropped it, and each
   `file:line` that still names it. It makes no network calls. If the scan
   fails, for example because the base ref is missing, record the failure,
   check the table by hand, and continue.
3. Fix each `refs` line, or record why the line is still correct.
4. Find each row of the table below that the change triggers, and check
   that documentation. The scan cannot see two cases. One is a renamed term
   that the code still uses in another place. The other is new behavior that
   no document describes yet.
5. Record one decision for each triggered row: `updated`, `not needed` with
   a reason, or `filed` with the issue URL.
6. Make small doc edits in this change. For larger work, file an issue with
   `forge issues create`, then link it with
   `forge issues dep add <new> --parent <id> --kind related_to`.
7. Do not stop landing for a documentation decision. Only a failed gate
   stops landing.

| The change touches | Check |
|---|---|
| Operator UI: `apps/reign-management`, `libs/ux-*`, `libs/ui-*` | Guides in `docs/product` that name a changed label, page, or step. A new published feature needs a `docs/product/features.yaml` record and a guide. A new form or view for a published feature needs a help target in `libs/product-docs/src/help-topics.ts`. `docs/product/README.md` holds the rules. |
| Shared UI: `libs/ui`, `libs/tokens` | `docs/design/design-language.md` |
| CLI verbs or flags: `tools/forge-cli`, `apps/reign-factory/cli`, `apps/reign-factory/reignlet` | The README of that CLI, and the skills and runbooks that run the command |
| Environment variables, configuration keys, ports, or deploy steps | `docs/runbooks`, especially `configuration-reference.md` |
| A project's responsibilities, inputs, or outputs | The `README.md` of that project |
| Nx targets, CI jobs, scripts, or repository workflow | `AGENTS.md`, `docs/agents`, and the skills in `.agents/skills` that name them |
| Behavior that an ADR or requirement states | §4 of `docs/governance.md` decides between an edit in place and a superseding record. Compute `content_hash` only with `npx nx run @reign/source:compute-hash --args="--path <file>"`. Run governance validation. |

When `docs/product` changes, select `npx nx run @reign/product-docs:build`
and `npx nx run @reign/product-docs:test` among the gates below.

Run the gates below once on the cleaned tree. Do not run a separate gate suite
for comment cleanup or defer cleanup until after validation. Any later edit
requires rerunning the affected checks before committing.

Follow [focused local validation](../testing-design/SKILL.md#focused-local-validation).
Select checks for this diff and its direct callers. Run those checks before
committing. Do not append every affected test tier or an aggregate suite.
Use Nx for the selected Dagger checks. Run governance validation only for
ADRs and requirements. Keep broader CI coverage gates unchanged.

Report each selected command and result. Fix failures before committing.
Do not use filtered profiles to claim coverage compliance.

### 4. Stage files
Stage only the files confirmed in step 1:
```bash
git add <file1> <file2> ...
```

### 5. Commit

Create a commit for each isolated change. Multiple commits are preferred over commits
that take too much responsibility. All commits should have bodies to explain the changes.

Construct a conventional commit message:
- Format: `<type>(<scope>): <description>`
- Types: `feat`, `fix`, `refactor`, `test`, `docs`, `chore`, `ci`
- Keep the subject line ≤ 72 characters

**Identify the relevant issue:**

If multiple issues are in-progress, determine which one this commit relates to:
- If `$ARGUMENTS` specifies an issue ID, use that one
- If the current branch name matches an issue's title/slug, use that one
- If unclear, ask the user which issue this work belongs to
- Only link an issue if the current work actually relates to it — do not attach unrelated issues

**Git trailers for traceability:**

Canonical rules: `AGENTS.md` § Commit Trailers. The steps below apply them.

Look up the issue's GitLab URL to connect the commit to the GitLab issue.
This creates the traceability chain: commit → GitLab issue → MR → time tracking.
The commit is the primitive the rest of that chain hangs off, so the trailers
belong on the commit itself rather than only in the MR description or issue state.

```bash
ISSUE_JSON=$(forge issues show <id> -o json)
ISSUE_URL=$(printf '%s' "$ISSUE_JSON" | jq -r '.URL // ""')
```

If the user provided an issue ID (or one is active), add git trailers referencing
the GitLab issue URL.

Choose a separate trailer for each issue according to `AGENTS.md`:
- `Closes <ISSUE_URL>` when the MR meets the issue's acceptance criteria.
- `Part of <ISSUE_URL>` when work is partial or acceptance requires evidence
  this MR cannot supply. `See:` remains banned because it does not express
  completion intent.

For an existing MR, preserve each issue's trailer choice in the MR's commits
and description. Completing a review fix does not complete the linked issue.
Before constructing the message, follow
[issue trailer selection](references/issue-trailers.md), including the shared
selector. Never promote an existing `Part of` reference to `Closes` in a
follow-up commit. If sources conflict, preserve `Part of` and flag the existing
closing reference for correction before merge.

Manual path, when `--stack-name` is omitted (no co-author trailers):
```bash
git commit -m "$(cat <<'EOF'
<type>(<scope>): <description>

<optional body>

<selected issue trailers, one per line>
EOF
)"
```

If there is no active GitLab issue URL, omit the issue trailer. Otherwise,
always include the selected `Closes` or `Part of` reference for traceability.

**How GitLab interprets `Closes`:**
- Auto-close fires when the commit or MR lands on the **default branch** (`main`).
  See https://docs.gitlab.com/user/project/issues/managing_issues/#closing-issues-automatically
- GitLab recognizes all of these closing keywords (case-insensitive): `Close/Closes/Closed/Closing`,
  `Fix/Fixes/Fixed/Fixing`, `Resolve/Resolves/Resolved/Resolving`,
  `Implement/Implements/Implemented/Implementing`. This repo uses **`Closes`** for consistency — do
  not mix variants in new commits.
- Multiple issues per line (via commas or `and`) are supported by GitLab, but this repo prefers
  one `Closes` per line for clarity in git history.

`Part of <ISSUE_URL>` does not auto-close the issue. Keep that choice in the
MR description too; a closing keyword there overrides a non-closing commit.

When `--stack-name` is set, keep the same commit-message construction and
trailers, but do not run `git commit` directly. `glab stack save` creates the
commit from the staged files, so double-committing would duplicate the change:

```bash
if [ -n "$STACK_NAME" ]; then
  glab stack switch "$STACK_NAME" 2>/dev/null || glab stack create "$STACK_NAME"
  glab stack save -m "$(cat <<'EOF'
<type>(<scope>): <description>

<optional body>

<selected issue trailers, one per line>
EOF
)"
  STACK_SOURCE_BRANCH=$(git branch --show-current)
fi
```

### 6. Push

If `--stack-name` was passed, skip the normal branch push and sync the native
stack instead:

```bash
if [ -n "$STACK_NAME" ]; then
  glab stack sync
else
  git pull --rebase
  git push -u origin $(git branch --show-current)
fi
```

`glab stack sync` pushes all branches in the stack and creates or updates the
corresponding merge requests. If it fails because stack metadata is missing or
unsupported, stop with `LAND_RESULT: status=blocked reason=glab_stack_sync_failed`
instead of falling back silently; the caller intentionally selected the stack
path.

If push fails due to conflicts, resolve with rebase and report.

A Factory worker on a GitHub repository pushes through its Gateway Git
remote, which its run grant lets push only the run's own branch, from the
head the supervisor read. A rejected push there is never rebased and pushed
again: stop with `LAND_RESULT: status=push_failed`. Rebases and force
pushes under a run grant go to a human.

### 7. Open MR

**A GitHub repository** (the worker has `REIGN_GATEWAY_CODE_HOST_API_URL`)
replaces this step's `glab` calls with two scripts that reach GitHub's
REST API only through the repository's Reign Gateway route, with the run's
Gateway credential. The worker holds no GitHub token: never call `gh pr`,
whose GraphQL Gateway refuses, or `api.github.com`, and never fall back to
either. Write the description to a file, then open the pull request:

```bash
.agents/skills/land/scripts/open-pr.sh --title "<type>(<scope>): <description>" --body-file "$DESCRIPTION_FILE"
# {"number":42,"url":"https://github.com/<owner>/<repo>/pull/42","created":true}
.agents/skills/review-ai/scripts/github-ci-status.sh
# {"state":"success|failure|canceled|pending|unknown|none","checks":[...]}
```

`open-pr.sh` targets `--base`, else `$REIGN_FACTORY_HARNESS_BASE_BRANCH`.
When the branch already has an open pull request into that base, the script
returns it with `"created":false`, including after GitHub refuses a second
create with 422: that is success, not a failure. Report its URL as the `mr` of
`LAND_RESULT`. The milestone, the SR&ED labels, the description check and
time tracking below are GitLab-only, so a GitHub run skips them and step 8.

Use `glab mr create` with a structured description. Link the MR to the GitLab issue so that
time tracking and SR&ED hours are attributable to specific work items.

If `glab mr create` fails because the git remote host does not match
`GITLAB_HOST` (e.g. an `ssh.gitlab.itmethods.com` remote), create the MR
via the API instead — canonical recipe in
`docs/agents/issue-tracker.md` § Create an MR.

**Gate milestone:** The **milestone slot is the delivery gate** (Internal
Demo / MVP / Compliance Ready), resolved from the issue's CAP epic parent
gate — every MR gets one; default to the active gate (currently MVP) when no
CAP resolves it. Never assign the retired SR&ED or epic-shaped milestones.
Pass `--label "factory:auto"` when creating or updating the MR.
SR&ED labels come after the MR exists, in the `/sred label` sub-step below.

```bash
# Extract GitLab issue IID from ISSUE_URL (e.g., .../issues/123 → 123)
ISSUE_IID=$(echo "$ISSUE_URL" | grep -o '[0-9]*$')

## IMPORTANT: Always pass --source-branch to glab mr create.
## Do NOT use --related-issue — it creates a new branch from the issue number
## instead of using the current branch. Link issues in the MR description instead.
##
## Target branch: if $TARGET_BRANCH was set from --target, pass it through.
## This is critical for stacked-diff workflows (e.g., invocations from
## /auto-stack, or /auto-task passing $REIGN_FACTORY_HARNESS_BASE_BRANCH under a
## supervisor stacked dispatch) where the MR must target a parent branch
## instead of main.
## Omitting --target-branch lets glab fall back to the project default.
TARGET_ARG=()
[ -n "$TARGET_BRANCH" ] && TARGET_ARG=(--target-branch "$TARGET_BRANCH")

MR_DESCRIPTION=$(cat <<'EOF'
## Summary

<1–3 bullet points describing the change>

## Testing

<what was tested and how>

## Documentation

<one line per triggered surface: updated, not needed (reason), or filed (issue URL)>

## Issues

<selected Closes or Part of reference for each issue, matching the commits>
EOF
)

if [ -n "$STACK_NAME" ]; then
  MR_IID=$(glab mr list --source-branch="${STACK_SOURCE_BRANCH:-$(git branch --show-current)}" --json | jq '.[0].iid')
  glab mr update "$MR_IID" \
    --label "factory:auto" \
    --title "<type>(<scope>): <description>" \
    --description "$MR_DESCRIPTION" \
    --milestone "<gate milestone title: Internal Demo | MVP | Compliance Ready>"
else
  glab mr create \
    --label "factory:auto" \
    --source-branch "$(git branch --show-current)" \
    "${TARGET_ARG[@]}" \
    --title "<type>(<scope>): <description>" \
    --milestone "<gate milestone title: Internal Demo | MVP | Compliance Ready>" \
    --description "$MR_DESCRIPTION"
fi
```

For `--stack-name`, the MR was created by `glab stack sync`; `/land` only finds
it and updates the normal Reign description, labels, and milestone. Include a
`## Risk` section in the description when the change itself introduces or
modifies `glab stack` usage, noting that GitLab labels the feature
experimental and that non-stack fallback paths remain intact.

In the `## Documentation` section, give a filed issue by its URL alone.
Never put a closing keyword such as `Closes`, `Fixes`, `Resolves`, or
`Implements` before it, even in a negative sentence. GitLab ignores the
negation and closes the issue when the MR merges.

**Capture the MR IID** for time tracking in the next step. The most reliable method
is to query for the MR you just created:
```bash
MR_IID=$(glab mr list --source-branch="$(git branch --show-current)" --json | jq '.[0].iid')
```

If there is no upstream remote (`glab` not configured), skip this step and report the push URL instead.

**Factory automation label.** Every MR created or updated by `/land` must have `factory:auto`.
This includes existing MRs, stacked MRs, and MRs created through the API fallback.
Add the label without replacing existing labels, then verify it:

```bash
glab api -R engineering/reign -X PUT "projects/:id/merge_requests/$MR_IID" -f add_labels="factory:auto"
glab api -R engineering/reign "projects/:id/merge_requests/$MR_IID" \
  | jq -e '.labels | index("factory:auto") != null'
```

If either command fails, stop with `LAND_RESULT: status=blocked reason=factory_auto_label_failed`.

**SR&ED labels and context.** Every MR goes through this, on the laptop and
in the harness. Invoke the sred skill on the new MR:

```
Skill({ skill: "sred", args: "label $MR_IID --apply" })
```

It resolves the SR&ED project from the MR's labels, its issues, their epics,
the changed paths, then the MR text, and adds the `sred-project::*` and
`swr:*` labels the MR lacks. Read its JSON: when `project` is set, append
this section to the MR description with `glab mr update "$MR_IID"
--description`, listing every `swr` value as `SWR-XXXX` and the `cap`:

```markdown
## SR&ED context

**Requirement(s):** SWR-XXXX (CAP-XXXX)
**Challenge:** <what was the technical uncertainty>
**Approach:** <what did we try>
**Outcome:** <what did we learn>
```

When `project` is null, keep `factory:auto` and report `sred=unresolved` with
the `paths.matched` counts in the land summary so the operator adds the
code area to a project record. When `confidence` is `low`, put
`sred=low-confidence` in the summary; an interactive run confirms the
project with the user first.

**If `--target` was passed, verify it was accepted.** `glab mr create` usually honors `--target-branch`, but if it fell back to main (e.g., because the base branch doesn't exist remotely yet), correct it explicitly:

```bash
if [ -n "$TARGET_BRANCH" ]; then
  ACTUAL=$(glab mr view "$MR_IID" --json | jq -r '.target_branch')
  if [ "$ACTUAL" != "$TARGET_BRANCH" ]; then
    glab mr update "$MR_IID" --target-branch "$TARGET_BRANCH"
  fi
fi
```

**Attaching screenshots or files to the MR.** If the MR description or a note
embeds an uploaded file (UI screenshots are the common case for frontend work),
follow [references/mr-uploads.md](references/mr-uploads.md): upload via `curl`
(glab can't multipart) and embed the response's `markdown` field **verbatim** —
`![alt](/uploads/<hash>/<file>)`. Never absolutize the `/uploads/...` path into
`https://<host>/<namespace>/<project>/uploads/...`; that legacy route hard-404s
on GitLab ≥ 17 and the image breaks for every viewer. After any description
update that embeds uploads, verify (and auto-fix) the URL form:

```bash
.agents/skills/land/scripts/fix-upload-urls.sh --check "$MR_IID" \
  || .agents/skills/land/scripts/fix-upload-urls.sh "$MR_IID"
```

### 8. Time tracking (BLOCKING in interactive mode)

- If `$TIME_SPENT` was passed via `--time`, record it directly: `/spend <duration>` on the MR. Skip the prompt.
- If `--interactive` is set (or `$TIME_SPENT` is missing and no caller flag indicates automation), ask the user in plain text how much time they spent on this work (e.g., "1h", "2h30m", "8h"). **Do NOT use AskUserQuestion** — it does not wait for free-text input. Just print the question and STOP. Wait for the user's reply before continuing to step 9.
- If `$TIME_SPENT` is missing AND the call is not interactive (no `--interactive`, no `--time`), skip time tracking and include `time=unlogged` in the land summary. The caller is expected to log time separately — `/auto-stack` rolls up duration at the epic level, and the operator can `/spend` on the closed MR afterward.

If the user does not provide time after being asked, note "Time not logged — follow up with `/spend Xh` on the MR"
as an action item in the handoff summary (step 12) and proceed.

Once the user provides a duration, record it on the MR:

```bash
glab api -X POST "projects/:id/merge_requests/$MR_IID/add_spent_time" -f duration=<time>
```

Note: `glab api` resolves `:id` automatically to the current project from the git remote.
`$MR_IID` must be the actual MR number captured from `glab mr create` output in step 7.

### 9. Mark completed acceptance implemented

For an issue referenced with `Part of`, keep its current open/in-progress
state: this MR does not fulfill its acceptance. Do not set it `implemented`.

For an issue referenced with `Closes`, the MR is open, so the work is done
but not delivered. Set the issue to
`implemented` — never close it here:

```bash
forge issues setstate <ID> implemented
```

`implemented` is non-terminal. The issue stays OPEN, and the commit's
`Closes <URL>` trailer closes it to Done when the MR merges. That is what
keeps **closed means merged** true. Closing here instead makes the issue
read as delivered while its MR is still in review, which over-reports epic
progress.

This applies to both harness and laptop runs. Do not run `forge issues close`
in either.

### 10. Agent cleanup

If `forge agent status` shows done agents or `.forge/agents/.active-id` exists, follow
[agent-cleanup.md](agent-cleanup.md). Otherwise skip to step 11.

### 11. Handoff summary

Build a handoff summary that gives a new context everything it needs to continue work.
Gather the data programmatically — do not guess or abbreviate.

**Gather context:**

```bash
# Branch stack: find parent branch and any children stacked on this one
CURRENT_BRANCH=$(git branch --show-current)
PARENT_BRANCH=$(git config branch.$CURRENT_BRANCH.merge 2>/dev/null | sed 's|refs/heads/||')
[ -n "$PARENT_BRANCH" ] || PARENT_BRANCH=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD | sed 's|^origin/||')

# Commits on this branch not in parent
COMMITS_AHEAD=$(git rev-list --count $PARENT_BRANCH..$CURRENT_BRANCH 2>/dev/null || echo "?")

# Other mf/ branches that fork from this branch (stacked children)
CHILD_BRANCHES=$(git branch --list 'mf/*' | while read b; do
  b=$(echo "$b" | tr -d '* ')
  [ "$b" = "$CURRENT_BRANCH" ] && continue
  MERGE_BASE=$(git merge-base "$CURRENT_BRANCH" "$b" 2>/dev/null)
  HEAD_OF_CURRENT=$(git rev-parse "$CURRENT_BRANCH" 2>/dev/null)
  [ "$MERGE_BASE" = "$HEAD_OF_CURRENT" ] && echo "$b"
done)

# Open issues on this branch's epic (if any). The provider-agnostic epic-status
# verb returns a numeric rollup (total / closed / remaining) over the epic's
# children. JSON is the default; keys are lowercase.
EPIC_JSON=$(forge issues epic-status "<parent-id>" -o json)
EPIC_TITLE=$(echo "$EPIC_JSON" | jq -r '.title')
EPIC_REMAINING=$(echo "$EPIC_JSON" | jq -r '.remaining')
EPIC_CLOSED=$(echo "$EPIC_JSON" | jq -r '.closed')
forge agent loop helper auto-stack inventory --epic="<parent-id>" | jq -r '.nodes[]? | select(.status != "closed") | .id'

# Open MRs on related branches
glab mr list --source-branch="$CURRENT_BRANCH" --json 2>/dev/null | jq -r '.[].web_url' 2>/dev/null
```

**Print the full handoff:**

```
## Handoff

### What landed
Committed:    <commit hash> — <subject>
Pushed:       origin/<branch>
MR:           <URL or "not created">
GitLab issue: <URL>
Time:         <duration logged, or "not logged">
Issue:        <ID> closed (harness run: <ID> open, closes at merge; or "none")
Validation:   <selected commands, scope, results, and limitations>
Docs:         <decision per triggered surface, or "no surface triggered">

### Branch stack
Base:         <parent branch this was forked from>
Current:      <current branch> (<N> commits ahead of base)
Children:     <branches stacked on top of this one, or "none">
Open MRs:     <list any open MRs on this branch or its parent>

If this is part of a stack, note the merge order — which branch must land first,
and which branches need rebasing after this one merges.

### Epic progress
Epic:         <$EPIC_TITLE and ID, or "none">
Progress:     <$EPIC_CLOSED closed / $EPIC_REMAINING remaining (from epic-status)>
Next work:    <list the next 1-3 open issues under the epic, with IDs>

### Critical path
List anything a new session needs to know to continue:
- Decisions made during this session that affect future work
- Known issues, test gaps, or TODOs filed as issues
- Dependencies between remaining work items
- Any blocked issues and what unblocks them
- Warnings (e.g., "rebase child branches after this MR merges")
```

Keep it factual. No filler, no recap of what the code does — the diff covers that.
Focus on state a new context cannot derive from `git log` or `forge issues ready` alone.

### 12. Review handoff

If an MR was created in step 7, offer to run the AI review pipeline:

```
AskUserQuestion:
  question: "Run AI review on !{MR_IID}?"
  header: "AI Review"
  options:
    - label: "Yes — run /review-ai"
      description: "Run code + security review via Dagger, post findings to MR"
    - label: "No — done"
      description: "Skip review for now"
  multiSelect: false
```

If "Yes", invoke `/review-ai !{MR_IID}`.
If "No", exit.
If no MR was created (push-only, no upstream), skip this step entirely.

If `/review-ai` fails, report the error but do not affect land's exit status — the
landing itself already succeeded. The user can retry manually with `/review-ai`.

## Machine-readable output

In non-interactive mode, `/land` may emit a single `LAND_RESULT:` line so orchestrators can
parse outcome without scraping prose. Statuses:

| Status | Meaning |
|---|---|
| `landed` | Commit pushed and MR created (or updated); include `mr=<IID>` and `url=<URL>` when available, and `sred=<labelled\|unresolved\|low-confidence>` from the `/sred label` sub-step, and `docs=<updated\|filed\|none>` from the step 3 documentation check: `filed` when any doc work went to an issue, else `updated` when this change edited documentation, else `none` |
| `scope_unclear` | File ownership could not be determined unambiguously from the claimed issue; caller must decide scope |
| `gate_failed` | A quality gate (pipeline, tests, lint) failed; include `stage=<gate>` |
| `push_failed` | Commit was created but push was rejected; include `reason=<one-line>` |
| `blocked` | Any other unrecoverable condition; include `reason=<one-line>` |

Callers (e.g. `/auto-stack`) should translate `LAND_RESULT` statuses to their own result
contracts — `scope_unclear` maps to `AUTO_STACK_RESULT: status=blocked reason=scope_unclear`.

## Important

NEVER add co-author information or Claude attribution.
Commits should be authored solely by the user.
Do not include any "Generated with Claude" messages.
Do not add "Co-Authored-By" lines.
Write merge requests and commit messages as if the user wrote them.
