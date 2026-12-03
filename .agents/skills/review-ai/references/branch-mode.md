# Branch mode

Read this file in current-branch and named-branch mode, after Phase 2 of
`SKILL.md`. It holds Phase 3 to Phase 7 for these modes. MR mode does not use
it. The sections that both modes use stay in `SKILL.md`:
[The binary](../SKILL.md#the-binary),
[Passing flags to a branch-mode target](../SKILL.md#passing-flags-to-a-branch-mode-target),
[Diff commands by target mode](../SKILL.md#diff-commands-by-target-mode), and
[Error handling: review fails](../SKILL.md#error-handling-review-fails).

## Contents

- Phase 3: [Prepare the branch review](#prepare-the-branch-review), [Named branch handling](#named-branch-handling)
- Phase 4: Local/branch mode, direct review functions
- [Phase 5: Interactive Findings (local/branch only)](#phase-5-interactive-findings-localbranch-only): [Presentation](#presentation), [Drill-down](#drill-down), [No findings](#no-findings)
- [Phase 6: Apply Fixes (local/branch only)](#phase-6-apply-fixes-localbranch-only)
- Phase 7: [Remove the review worktree](#remove-the-review-worktree-named-branch-mode-only), [Final summary](#final-summary)

## Phase 3: Diff Generation

### Prepare the branch review

Branch mode runs the `ai-review:code` and `ai-review:security` targets, and
both read the diff path from `REVIEW_DIFF`. Run the setup script once, in its
own Bash call, and keep its output in the scratchpad:

```bash
bash <SKILL_DIR>/scripts/prepare-branch-review.sh <branch> >"<SCRATCHPAD>/review-env"
```

Leave out `<branch>` to review the current branch. The script prints shell
assignments, one per line:

| Line | Named branch | Current branch |
|---|---|---|
| `REVIEW_REF=<sha>` | the commit under review | not printed |
| `REVIEW_SOURCE=<dir>` | a detached worktree at `REVIEW_REF` | not printed |
| `REVIEW_DIFF=<file>` | `git diff main..."$REVIEW_REF"` | `git diff main...HEAD` |

Each Bash call gets a fresh shell. Start every later call that needs the
values with `. "<SCRATCHPAD>/review-env" &&`. The output also works with
`eval "$(bash <SKILL_DIR>/scripts/prepare-branch-review.sh <branch>)"` when
one Bash call does all the work.

| Exit | Meaning | Action |
|---|---|---|
| 0 | ready | continue to Phase 4 |
| 2 | the branch resolves neither on `origin` nor locally | report it and exit |
| 3 | the diff is empty. The script already removed its worktree | report "No changes to review" and exit |
| 1 | a git command failed. The reason is on stderr | report it and exit |

In MR mode, skip this step. `scripts/review-mr.sh` writes the diff into its
own `mktemp -d` run directory.

### Named branch handling

Do not check out the branch under review. The wrapper, the flags file,
`project.json`, and the prompt files come from your own checkout. The reviewed
commit reaches `ai-review` only through `--source`, which the wrapper sets from
`REVIEW_SOURCE`.

`scripts/prepare-branch-review.sh <branch>` fetches the branch (a failed fetch
is fine), takes `origin/<branch>` and then the local `<branch>` as
`REVIEW_REF`, adds the detached worktree, and writes the diff. Phase 7 removes
the worktree.

## Phase 4: Review Execution

### Local/branch mode — direct review functions

Run `ai-review code-review` and then `ai-review security-review` through the
two targets. Start the security review after the code review returns.

**Progress feedback:** Each review takes several minutes. Before you start each call, show the user the matching progress message:
- Before code review: "Running code review with ai-review. This takes several minutes..."
- After code review completes: "Code review complete. Starting security review..."
- After security review completes: "Security review complete. Processing findings..."

This prevents the user from thinking the session is stuck.

Local mode needs no GitLab token (no API writes). Emit the resolved command Phase 2 picked. Never emit the angle-bracket schema below as-is.

**Always add `--json-output`.** The targets do not set it. Without it the
binary prints plain review text, and Phase 5 has no `ReviewResult` JSON line
to parse.

Every command in this section starts with the Phase 3 values and sends stdout
to a log file per review, `ai-review-code.log` or `ai-review-security.log`
under `<SCRATCHPAD>`. Phase 5 reads the result from that file.

**Most common case (Codex via auth.json):**

```bash
. "<SCRATCHPAD>/review-env" && \
REVIEW_DIFF="$REVIEW_DIFF" REVIEW_SOURCE="$REVIEW_SOURCE" \
npx nx run @reign/source:ai-review:code -- --json-output </dev/null >"<SCRATCHPAD>/ai-review-code.log"
```

In current-branch mode `REVIEW_SOURCE` is empty, and the wrapper then reviews
your own checkout.

The same command runs on a Linux worker. There the wrapper takes the provider
and the model from the worker's own agent (`REIGN_FACTORY_HARNESS_AI_BINARY` and
`REIGN_FACTORY_HARNESS_AI_MODEL`), and the CLI reads the credential the harness gave
it: the auth file behind `CODEX_HOME` for Codex, the leased subscription token
for Claude.

Security review is the identical shape with `ai-review:security` in place of
`ai-review:code` and `ai-review-security.log` in place of `ai-review-code.log`.
The target already points at `.ai-review/security-review.md`, so nothing else
changes.

**Claude OAuth resolution:**

```bash
. "<SCRATCHPAD>/review-env" && \
REVIEW_DIFF="$REVIEW_DIFF" REVIEW_SOURCE="$REVIEW_SOURCE" \
CLAUDE_CODE_OAUTH_TOKEN=$(security find-generic-password -a "ai-review" -s "claude-oauth-token" -w) \
npx nx run @reign/source:ai-review:code -- --json-output </dev/null >"<SCRATCHPAD>/ai-review-code.log"
```

The wrapper detects the Claude token and reviews on Claude at the
`ai-review` default model. With a Codex credential on the same machine, add
`AI_REVIEW_PROVIDER=claude \` before `npx`, because the detection order puts
Codex first.

On Linux this path applies when `CLAUDE_CODE_OAUTH_TOKEN` is set in that
shell. An operator exports it by hand. A supervisor-dispatched worker whose
target has a `claude-oauth` pool scoped to it gets it from the harness, which
reads the leased member's token file into the AI CLI's environment.

A Keychain preamble puts a command substitution next to a redirect, which the
bash guard refuses. Under the guard, write the command into a scratchpad
script as [Running commands under the bash guard](bash-guard.md#running-commands-under-the-bash-guard)
shows, and run the script.

**Schema (for other resolutions — substitute, do not emit literally):**

```text
. "<SCRATCHPAD>/review-env" && \
REVIEW_DIFF="$REVIEW_DIFF" REVIEW_SOURCE="$REVIEW_SOURCE" \
<REVIEW_AUTH_ENV_PREAMBLE>
<REVIEW_PROVIDER_ENV>
npx nx run @reign/source:ai-review:code -- --json-output </dev/null >"<SCRATCHPAD>/ai-review-code.log"
```

Substitution rules: if `REVIEW_AUTH_ENV_PREAMBLE` or `REVIEW_PROVIDER_ENV` is empty, drop that entire line, including its trailing backslash, so the next line starts the chain cleanly. Never emit angle-bracket placeholders literally. Keep the trailing `</dev/null`, for the reason [The binary](../SKILL.md#the-binary) gives.

Merge the findings from both into a single list for Phase 5.

## Phase 5: Interactive Findings (local/branch only)

Parse the `ReviewResult` JSON from each review output.

**Output shape.** With `--json-output`, `ai-review code-review` and
`ai-review security-review` print the typed `ReviewResult` (schema below) as
one JSON line. Both providers produce this shape. Without the flag the binary
prints plain review text and no JSON, so re-run a review that missed it.

**Extracting it.** Nx prints its own header and footer around the command
output, so do not feed the log to `jq` as it is. The object lands on its own
line in the log file Phase 4 wrote:

```bash
grep -o '^{.*}$' <SCRATCHPAD>/ai-review-code.log | jq '.findings | length'
```

Read `ai-review-security.log` the same way. An empty `findings` array is the
clean signal. A finding whose severity is missing or unrecognised counts as
`Unknown`, and `Unknown` blocks.

The structure (from the `ai-review` module, `review/types.go`):

```json
{
  "summary": "Overall review summary text",
  "effort": 3,
  "findings": [
    {
      "file": "path/to/file.go",
      "new_line": 42,
      "severity": "High",
      "message": "Full explanation of the issue and what should be changed",
      "fix_prompt": "Specific instruction for Claude Code to apply the fix"
    }
  ]
}
```

**Field reference** (from `Finding` struct in `review/types.go`). These are the
keys a `--json-output` run emits, every time:
- `file` — file path
- `new_line` — line number in the new version of the file
- `severity` — one of: `Critical`, `High`, `Major`, `Minor`, `Suggestion`
- `message` — full description of the finding
- `fix_prompt` — actionable instruction for applying the fix (optional, may be empty)

A run may also carry a top-level `description` object (`summary`,
`change_types`, `file_summaries`) alongside `summary` and `effort`. It feeds
the MR description update in MR mode and is ignored here.

**Diff scope note.** `severity` here is subject to the diff scope discipline
rule in [Approval policy](approval-policy.md#approval-policy-shared-across-review-auto-auto-fix-auto-queue-merge).
Present and treat a finding whose `file`/`new_line` falls outside
`$REVIEW_DIFF` as informational at most, never as grounds to block. In
local/branch mode there is no MR label to gate, but the same discipline keeps
the interactive list honest about what belongs to this diff versus pre-existing
content. Accepted-risk adjudication (same section) is MR-mode specific. It
depends on a scoped label and resolved discussion threads that only exist on
a GitLab MR, so it does not apply to local/branch findings.

### Presentation

1. Show summary line: `N findings - X critical, Y high, Z major, W minor, V suggestion`
2. List findings grouped by severity (Critical first, then High, Major, Minor, Suggestion)

Use this shape, numbered across both reviews:

```
5 findings - 1 critical, 1 high, 0 major, 2 minor, 1 suggestion

Critical
  #1 [code] cmd/server/handler.go:42 - Missing null check
High
  #2 [security] internal/db/query.go:118 - SQL injection risk
Minor
  #3 [code] internal/db/query.go:130 - Unused return value
  #4 [code] cmd/server/main.go:17 - Log line has no request id
Suggestion
  #5 [code] README.md:12 - Stale example flag
```

Use `AskUserQuestion` for navigation:

```
AskUserQuestion:
  question: "Which finding do you want to inspect?"
  header: "AI Review Findings"
  options:
    - label: "Finding #1"
      description: "[Critical] Missing null check — cmd/server/handler.go:42"
    - label: "Finding #2"
      description: "[High] SQL injection risk — internal/db/query.go:118"
    - label: "Done"
      description: "Proceed with approved fixes"
  multiSelect: false
```

### Drill-down

When the user selects a finding, show the full detail:

```
## Finding #{N}

**Severity:** {Critical | High | Major | Minor | Suggestion}
**Source:** {code review | security review}
**File:** `{file}:{new_line}`

### Issue
{full message text}

### Fix Prompt
{fix_prompt — what the subagent will do if Fix is selected}
```

In named branch mode, leave out the Fix Prompt heading and skip the action
question below. Phase 6 applies no fix there. Go back to the navigation
question.

In current-branch mode, use `AskUserQuestion` for the action decision:

```
AskUserQuestion:
  question: "What action for Finding #{N}?"
  header: "Finding #{N}: {severity}"
  options:
    - label: "Fix"
      description: "Apply the fix using a subagent (uses the fix_prompt above)"
    - label: "Skip"
      description: "Skip this finding — no action"
  multiSelect: false
```

After the user decides, return to the navigation `AskUserQuestion` for remaining findings. Repeat until the user selects **"Done"**.

### No findings

If both reviews return zero findings, report "Review clean — no findings" and proceed directly to Phase 7 cleanup.

## Phase 6: Apply Fixes (local/branch only)

In named branch mode, skip this phase and report the findings. A fix would
land in the detached review worktree, and Phase 7 removes it.

After the user reviews all findings, group approved fixes by file:

```
file_a.go → [finding #2, finding #5]
file_b.go → [finding #3]
file_c.go → [finding #7, finding #8, finding #11]
```

Dispatch one subagent per file group, **sequentially** — wait for each to complete before you start the next.

**Worktree exception:** Fix subagents run without worktree isolation, directly on the current branch. This is an intentional exception to the "all subagents MUST use worktree isolation" rule in `AGENTS.md`. Rationale: the skill dispatches subagents sequentially with no parallel execution, so there is no conflict risk. Worktree isolation would complicate the edit-in-place workflow since fixes need to land on the working branch.

**Subagent prompt template:**

```
Apply the following fixes to the file: {file_path}

{For each finding in this file group:}
- Finding #{N} (line {new_line}): {fix_prompt}

Rules:
- Use the Edit tool to apply changes. Do not use Write.
- Do not modify unrelated code.
- Read the file first to understand full context before editing.
```

**Subagent tool access:**

| Tool | Available |
|------|-----------|
| Read | yes |
| Edit | yes |
| Grep | yes |
| Glob | yes |
| Bash | **no** |
| Agent | **no** |
| Write | **no** |

If a subagent fails, report which finding(s) it could not fix and continue with the remaining file groups.

**No automatic commit.** The user reviews the changes with `git diff` and commits when satisfied.

## Phase 7: Cleanup & Summary

### Remove the review worktree (named branch mode only)

When `<SCRATCHPAD>/review-env` sets `REVIEW_SOURCE`:

```bash
. "<SCRATCHPAD>/review-env" && git worktree remove --force "$REVIEW_SOURCE"
```

### Final summary

```
## AI Review Complete

### Review
- **Engine:** `ai-review` binary from the `tools/gotools` pin (host CLI)
- **Scope:** code review + security review
- **Diff:** main...HEAD (N files, M lines)

### Findings
- **Total:** N findings
- **By severity:** X critical, Y high, Z major, W minor, V suggestion

### Actions
- **Fixed:** N findings across M files
  - `path/to/file_a.go`: finding #2, finding #5
  - `path/to/file_b.go`: finding #3
- **Skipped:** N findings

### Next Steps
- Review changes: `git diff`
- Commit when satisfied
```
