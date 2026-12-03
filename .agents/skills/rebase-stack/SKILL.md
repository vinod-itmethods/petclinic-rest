---
name: rebase-stack
description: "Use when the user says '/rebase-stack' or asks to rebase a stacked branch chain, cascade rebases downstream, or restack dependent branches after the base changes. Non-interactive by default; always emits a REBASE_RESULT line."
user-invocable: true
---

# Rebase stack

Rebase a GitLab MR stack from root to leaves and push each selected branch.
A branch argument selects where to discover the stack; it does not limit the
work to that branch. Follow the caller's existing authorization. Never add
an approval gate to a Factory-dispatched conflict repair.

## Inputs

| Argument | Meaning |
| --- | --- |
| `<branch>` | Start branch; defaults to the checked-out branch. |
| `EXPECTED_HEAD=<sha>` | Supervisor-observed head of the start branch, even when that branch is a child. |
| `--review` | Local interactive runs only: ask for scope and conflict-resolution choices. |
| `--no-resolve` | Stop at the first conflict, including when combined with `--review`. |

Default: process the whole stack and resolve conflicts without asking.
Factory workers have no user available. Treat a Factory-dispatched task,
`REIGN_FACTORY_HARNESS_ISSUE_ID`, or supplied `EXPECTED_HEAD` as an unattended run.
Reject `--review` in an unattended run with `validation_failed`; never ask
questions or wait for a person. Missing inputs, credentials, ambiguous
history, or an unsettled design decision produce a structured stop instead.
A Factory task missing its observed `EXPECTED_HEAD` also fails preflight;
do not replace it with the current remote head.

Reject unknown flags, multiple branch arguments, or an empty supplied
`EXPECTED_HEAD` as a preflight failure. Keep the start branch distinct from
the root and from the branch currently being rebased.

All runs use the same validation and pinned-lease procedure, including
branches with native GitLab stack metadata. Do not call `glab stack sync`:
it cannot enforce this procedure's per-branch gates and leases.

## Route

```mermaid
flowchart TD
    A[Preflight] --> B{Ready?}
    B -->|No| R[Report outcome]
    B -->|Yes| D[Discover and snapshot]
    D --> E{Scope ready?}
    E -->|Failure| R
    E -->|Local review only| W[Wait for answer]
    W --> E
    E -->|Yes| J[Check all selected histories]
    J -->|Failure| R
    J -->|Pass| K[Prepare next branch]
    K -->|Failure| R
    K -->|Ready| F[Rebase next branch]
    F -->|Clean or no-op| V[Validate]
    F -->|Conflict| G{Resolve?}
    F -->|Other failure| R
    G -->|No| R
    G -->|Local review only| X[Wait for answer]
    X --> G
    G -->|Yes| H[Resolve and continue]
    H -->|More conflicts| G
    H -->|Complete| V
    H -->|Failure| R
    V -->|Repairable| I[Apply supported repair]
    I -->|Changed| V
    I -->|Cannot repair or unchanged| R
    V -->|Failure| R
    V -->|Pass| P[Push pinned lease]
    P -->|Failure| R
    P -->|More branches| K
    P -->|Done| R
```

### 1. Check the workspace and execution mode

1. Record `ORIGINAL_BRANCH` and resolve the start branch from the inputs.
   Check `git status --short`, staged changes, and any in-progress rebase.
   Stop for tracked changes, detached HEAD, or an existing rebase; preserve
   the workspace. Report untracked files and continue unless they obstruct
   a checkout. Do not stash or delete files automatically.
2. Verify GitLab authentication with `glab auth status` and confirm the
   selected repository. A missing credential is a preflight failure.
3. Apply the unattended/local input rules above before asking any question.
   Copy `scripts/prepare-branch.sh` from this loaded skill into a fresh
   temporary directory and record its absolute path as `PREPARE_HELPER`.
   Use that same copy throughout: a branch checkout can remove or replace
   the repository's skill files. Remove only this run's copy at cleanup.

### 2. Discover the stack and capture the remote heads

1. Fetch all open MRs with pagination:

   ```bash
   glab api 'projects/:id/merge_requests?state=opened&per_page=100' --paginate \
     | jq -s 'flatten | [.[] | {iid, source_branch, target_branch}]'
   ```

2. Build `PARENT_OF[source]`, `CHILDREN_OF[target]`, and `IID_OF[source]`.
   Stop if the start branch has no open MR. Walk parents to the root, then
   breadth-first through all children. Detect cycles in both walks; stop
   on a repeated branch or a parent walk exceeding 50 levels. A single MR
   is a valid stack. Store the ordered `{branch, target, iid}` entries as
   `STACK_CHAIN`; every parent must precede its children.
3. If a retargeted MR makes the chain look incomplete, inspect its GitLab
   MR dependency edges (`merge_requests/<iid>/blocks` and `/blockees`).
   Use them to explain the ordering; never delete dependencies or infer
   permission to change MR targets. Stop if the intended chain is unresolved.
4. Fetch all branch heads once, including in a single-branch clone:
   `git fetch origin '+refs/heads/*:refs/remotes/origin/*'`.
   Immediately record each member's fetched
   `refs/remotes/origin/<branch>` SHA as `ORIGIN_HEAD[branch]`. Stop if any
   required ref is missing. Keep these values immutable throughout the run;
   do not fetch again or replace a lease after a rejection.
5. Assign each branch its expected SHA using this table:

   | Branch | Expected SHA |
   | --- | --- |
   | Start branch with `EXPECTED_HEAD` | The supplied SHA |
   | Start branch without `EXPECTED_HEAD` | `ORIGIN_HEAD[branch]` |
   | Every other member, including ancestors of the start branch | `ORIGIN_HEAD[branch]` |

### 3. Select scope

Show a table of branch, target, and MR IID in execution order; use a Mermaid
fork diagram if the table cannot make the parentage clear.

Without `--review`, process all members. With `--review`, ask whether to
process all members or stop after a selected entry in that order. Wait for
an answer before changing a branch. Keep only the selected prefix; report
all later members as skipped. Do not add this question to automatic calls.

### 4. Prepare and rebase each selected branch

Before any checkout, rebase, or push, check every selected member:

```bash
bash "$PREPARE_HELPER" --check <branch> <ORIGIN_HEAD> <expected>
```

Use the captured fetched SHA and expected lease from step 2. All checks
must pass before the first branch changes. Then, for each member in order,
repeat the check while preparing its local branch:

```bash
bash "$PREPARE_HELPER" --apply <branch> <ORIGIN_HEAD> <expected>
# Only after preparation succeeds:
git rebase origin/<target>
```

The helper never fetches, pushes, rebases, or resets a branch. It applies
this policy before rebasing:

| Local branch relative to the fetched head | Preparation |
| --- | --- |
| Missing | Create it at the captured fetched SHA. |
| Equal | Check it out unchanged. |
| Behind | Fast-forward to the captured SHA; preserve remote-only commits. |
| Ahead | Keep the local commits; the fetched head must be an ancestor. |
| Diverged | Stop; preserve both histories without merging, resetting, or prompting. |

Local unpublished commits remain part of the branch's contribution and will
be rebased and pushed under the selected scope. Report that consequence in
the scope table. Do not discard them or use a force checkout to bypass a
worktree or untracked-file obstruction.

Map helper exit codes to the central result contract: `2` means
`push_rejected` (the supplied observed head already differs from the fetched
head); `3` means `validation_failed` (diverged histories); `1` means
`validation_failed` with the actual preparation error. Set `stopped_at` to
that member, even if no branch has been processed yet. Never ask the Factory
to choose a history or to approve a repair. Other checkout/rebase failures
also stop without discarding work.

A clean or no-op rebase goes to validation. For conflicts, list the paths
with `git diff --name-only --diff-filter=U` and apply this decision table:

| Condition | Action |
| --- | --- |
| `--no-resolve` | Stop with `conflict`; leave the rebase in progress. |
| Automatic call | Resolve without asking. |
| Local `--review`, no answer for this branch yet | Ask whether to resolve; wait. |
| Resolution already accepted for this branch | Continue resolving later conflicts without asking again. |
| User declines | Stop with `conflict`; leave the rebase in progress. |

Read both sides and preserve their intended behavior. Stage only resolved
paths and run `GIT_EDITOR=true git rebase --continue`. Repeat for further
conflicts. Read [repairs.md](references/repairs.md) when the conflict involves
content already on the base, dependency drift, or a new check rejecting
base code. If the intended resolution needs an unsettled design decision,
stop with `conflict` and name it. For other rebase errors, report the actual
error as `validation_failed`.

### 5. Validate the rebased branch

Follow [validation.md](references/validation.md) before every push,
including clean and no-op rebases. On a failed prerequisite or gate, stop
the gate sequence and classify the failure before continuing.

For a supported repair, follow [repairs.md](references/repairs.md), record
what changed, and rerun the selected checks for the repair. If the same failure persists
without a new supported repair, stop with `validation_failed`. Keep the
branch and any repair changes for inspection. Never lower coverage, remove
a check, or invent a public-contract change to make validation pass.

### 6. Push once with the recorded lease

After validation passes:

```bash
git push --force-with-lease=<branch>:<expected> origin <branch>
```

Use the expected SHA assigned in step 2. Never use bare `--force-with-lease`
or `--force`. A successful push completes this member; continue to the next.

On any failed push, stop the cascade with `push_rejected`. Preserve the
actual error: a lease mismatch, protected-branch denial, authentication
failure, and transport failure are different causes. Do not claim the head
changed unless the evidence shows it. Do not fetch, retry, change the lease,
or reset a branch. If a transport failure leaves acceptance unknown, report
that uncertainty; do not count an unconfirmed push as completed.

### 7. Report and leave the workspace

Follow the single [result contract](#result-contract) below on every terminal
path, including preflight failures. Do not emit a terminal result while
waiting for a requested interactive answer.

Keep the current branch after conflict or validation failure. After success
or push failure, return to `ORIGINAL_BRANCH` only if the working tree is
clean and no rebase remains in progress. If checkout fails, report the
cleanup error without hiding the original outcome or claiming a clean handoff.
Never abort a stopped rebase or discard local changes as cleanup. Remove
this run's temporary helper copy on a terminal outcome.

## Result contract

First report each member as pushed, conflicted, validation failed, push
failed, or skipped. Include repairs, selected cutoff, and the branch left
checked out. Say the cascade completed only when all selected members pushed.

Then emit exactly one line:

```text
REBASE_RESULT: status=<status> mechanism=manual rebased=<M>/<N> branches=<pushed-branches> stopped_at=<branch-or-empty> [detail="<error>"]
```

| Field | Rule |
| --- | --- |
| `status=complete` | All selected branches pushed and required validation passed. |
| `status=conflict` | Conflict resolution stopped, was declined, or was disabled. |
| `status=validation_failed` | Preflight, discovery, checkout, rebase without conflicts, or validation failed. |
| `status=push_rejected` | The observed head differs from the fetched head, or a push failed; `detail` identifies the cause. |
| `mechanism` | Always `manual`, for both local and Factory runs. |
| `rebased=M/N` | M confirmed pushes out of N selected branches. Use `0/0` before scope is known. |
| `branches` | Comma-separated branches with confirmed successful pushes, in order. Empty if none. |
| `stopped_at` | Exact failed source branch when known; empty on complete. Before discovery, use the start branch if known. |
| `detail` | Required for every non-complete outcome; optional on complete. |

Keep `detail` on one line, at most 200 characters. Use the first actionable
error from the failing command; for a deliberate stop, state the condition
(e.g. conflict resolution disabled). Replace embedded double quotes with
single quotes. Do not put credentials in the result. The caller uses
`stopped_at` to charge the failed member and `detail` to identify repeated
failures, so preserve the branch name and cause accurately.

```text
REBASE_RESULT: status=conflict mechanism=manual rebased=1/2 branches=ca/root stopped_at=ca/child detail="conflict resolution disabled; src/main.go unresolved"
REBASE_RESULT: status=push_rejected mechanism=manual rebased=0/1 branches= stopped_at=ca/root detail="remote rejected force push to protected branch"
```
