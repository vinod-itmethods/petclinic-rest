# Approval policy and comment metadata

Read this file when you need the policy behind the `ai-*-review::approved`
label, the format of the AI comment metadata, the diff scope rule, or the
accepted-risk rule, or when you list unresolved findings for display.

## Listing unresolved findings for display

Use `scripts/list-unresolved.sh <project_id> <mr_iid>` whenever you need the *content* of unresolved findings. Example: render a severity/file/line table in the summary shown to the user before the `/review-mr` handoff. The script returns a JSON array with `severity`, `file`, `line`, `discussion_id`, `note_id`, and a 200-char `snippet` per finding, sorted by severity then location.

This exists for two reasons. An inline "unresolved + severity + position" query is a jq quoting hazard (bare `//` inside object constructors does not parse). Also, the severity extraction needs to follow the Comment Metadata Contract (frontmatter first, bolded prose as legacy fallback). The script keeps every invocation consistent with that contract and off the quoting trap.

**Scope boundary.** Use this output for display only. Do not use the script output to re-count threads or re-derive the approval label. The `REVIEW_RESULT` line from `ai-review` is the single source of truth for that (see [Structured output for orchestration](../SKILL.md#structured-output-for-orchestration)). If the two ever disagree, trust `REVIEW_RESULT`.

## Comment Metadata Contract (single source of truth)

The `ai-review` pipeline prefixes every AI-authored note with
an HTML-comment frontmatter block the writer emits via `FormatAIFrontmatter`:

```
<!-- ai-review {"schema":1,"kind":"finding","review_type":"code","severity":"Critical","file":"handler.go","line":42} -->
**Critical**: SQL injection in handler.go
…
```

- `kind` is `finding`, `summary`, or `resolution`.
- `review_type` is `code` or `security`.
- `severity` is one of `Critical`, `High`, `Major`, `Minor`, `Suggestion` (set only when `kind == finding`).
- `schema` lets a future format evolution fail closed on older readers.

The older `**Severity**:` prose marker is still present for human readability
and works as a legacy fallback for pre-frontmatter comments. **Read the
frontmatter first in all tooling.** Reviewers can rewrite the prose line, and
the frontmatter stays the stable contract.

## Approval policy (shared across review-auto, auto-fix, auto-queue-merge)

The pipeline applies the `ai-*-review::approved` label when the set of
unresolved AI findings is "clean" under this policy:

- `Critical`, `High`, `Major`, `Unknown` — any count blocks.
- `Minor` — blocks when the count reaches **2** (one stray Minor is polish — two or more is a pattern worth a human look).
- `Suggestion` — never blocks.

`ai-review` enforces this policy in `review/severity.go` of the `ai-review`
module (`ClassifyForApproval`, `MinorApprovalThreshold`). Skills forward its
`REVIEW_RESULT` line as [Structured output for orchestration](../SKILL.md#structured-output-for-orchestration)
says and never re-compute it.

Two further constraints govern what counts as "clean" under this policy.
Both are part of the same contract `ClassifyForApproval` must honor. Both
exist because each was observed to break the fix loop of a real MR (!1223).

### Diff scope discipline

A finding only blocks if it anchors to a file and line inside the MR's own
diff range. That range is the same `origin/${TARGET_BRANCH}...HEAD` range
Phase 3 resolves into `$REVIEW_DIFF` (see [Diff commands by target mode](../SKILL.md#diff-commands-by-target-mode)).
Content the reviewer can see outside that range (parent-branch code,
already-merged files, anything the MR happens to sit on top of) may inform
context and severity judgment. But a problem confined to that content is out
of scope for the MR under review. Fixing pre-existing issues the MR did not
introduce and does not touch is not this MR's job.

A finding anchored outside the diff range:
- Cannot withhold the `ai-*-review::approved` label, so `ClassifyForApproval`
  counts it as none of `Critical`, `High`, `Major`, or `Minor`.
- Can be recorded as a `Suggestion`-level note if the reviewer judges it worth
  flagging, and at no higher severity.

This applies uniformly to code review and security review. A vulnerability
that already shipped on `main` belongs to `main`. File a follow-up issue for
it, and let the diff under review pass on its own content.

### Accepted-risk adjudication

An MR may carry a scoped label recording a human's deliberate risk decision:
`ai-security-review::accepted-risk` (security axis) or
`ai-code-review::accepted-risk` (code axis). A human sets that label, not the
review pipeline. It means a human saw, discussed, and knowingly accepted the
finding. The merge gate is human approval, not the AI label. Re-litigating
an adjudicated finding every review round produces no new information and
only burns fix rounds. On !1223 a re-raised accepted-risk finding never let
the fix loop converge, and the MR escalated to needs-human for nothing.

When an MR carries one of these labels, the review for that axis must:
- Leave the `::accepted-risk` label untouched. Never overwrite it with
  `::approved` and never remove it. The review records provenance and
  verdict. It does not overrule a human's accepted-risk call.
- Not re-raise, as a blocking finding, any issue a human already
  adjudicated. The identity test is the resolved discussion thread on the MR.
  A finding that describes the same underlying issue as a thread the human
  resolved when applying the `::accepted-risk` label is adjudicated,
  even if line numbers have shifted since (rebases move lines — they do not
  un-adjudicate a finding). File/line/category matching is a heuristic for
  spotting the correspondence, not the definition. A matching issue may be
  restated as a non-blocking `Suggestion` note for continuity, but it must
  not block.
- Still raise, at its real severity, any genuinely new finding — one no
  resolved thread covers. Accepted-risk covers the specific thing a human
  looked at, not a blanket exemption for the whole axis.
