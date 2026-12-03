# Repair a rebased tree

Read when conflicts or validation failures fit one of the cases below.
Apply repository design and testing skills before modifying code or tests.
Record the paths changed and the reason in the human summary. The terminal
result's `detail` remains the failure cause when the repair does not succeed.

## Content already on the base

1. Inspect the actual rebase base with `git show <base>:<path>` and compare
   the branch's intended change. Prefer the base for a stale duplicate;
   preserve the branch's net-new behavior. File existence alone does not
   establish that two implementations are equivalent.
2. When the base version is the intended resolution, select it explicitly:

   ```bash
   git show <base>:<path> > <path>
   git add <path>
   ```

   Avoid `--ours`/`--theirs` shorthand, whose sides change during rebase.
3. For `go.work`, preserve the base's registrations and the branch's intended
   new workspace modules. Then repair dependency metadata below.
4. If the implementations intentionally diverge and neither the branch nor
   its task settles the choice, return a conflict stop naming the decision.

## Dependency metadata drift

1. Inspect missing or duplicate workspace entries and the failing module's
   `require`, `replace`, and sum files. Restore intended workspace members
   from the branch and base. Do not register every on-disk `go.mod`: tooling
   and Dagger modules can intentionally live outside the workspace.
2. Run `go mod tidy` in each affected module using the repository's pinned
   Go toolchain. Recheck through `npx nx run-many -t tidy --projects="$AFFECTED"`.
   If the affected query is empty, inspect the diff and name the modules explicitly.

3. Inspect the resulting diff and select checks through
   [focused local validation](../../testing-design/SKILL.md#focused-local-validation). If they pass and the repair has a diff, stage only those paths and commit with the
   repository's authorship and issue trailers before pushing. Amend only a
   repair commit created in this run, never an unrelated top commit.
4. If the module graph still fails and there is no supported correction,
   stop with the remaining error and leave the repair uncommitted.

## A new branch check rejects code added on the base

Use this route only when both facts are established:

- The branch introduced the failing analyzer, invariant, or gate.
- The base introduced the offending code; the branch did not introduce it.

Inspect the branch commits and the offending lines, not just whether the
file exists on the base. Apply the convention already established by the
branch to the new base code: use its governed constants, extend its owning
catalog, or include new fields in its invariant as appropriate. Preserve
public behavior and the check itself.

Run the failing check and selected checks for its direct callers. Commit supported
repairs with the repository's normal traceability. If the fix needs a new
owner, public-contract change, or unsettled design decision, return a
validation failure naming that decision rather than guessing.
