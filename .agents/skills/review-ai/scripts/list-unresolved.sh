#!/usr/bin/env bash
# list-unresolved.sh — canonical "unresolved AI-review findings" query.
#
# Usage:
#   list-unresolved.sh <project_id> <mr_iid>
#
# Output: JSON array of objects, sorted by severity (Critical → Unknown),
# then file, then line:
#
#   [
#     {
#       "severity":     "Major" | "High" | ... | "Unknown",
#       "file":         "path/to/file.go" | null,    # null for general (non-inline) threads
#       "line":         42 | null,
#       "discussion_id": "635ac647…",
#       "note_id":      17140,
#       "snippet":      "first non-comment line of the finding body, ≤200 chars"
#     },
#     …
#   ]
#
# Why this script exists
# ----------------------
# The composed query "unresolved + severity + position" is something every
# /review-ai invocation wants after Dagger finishes posting. Composing it
# inline in jq is a notorious quoting trap (bare `//` alternatives inside
# `{…}` object constructors do not parse), and the severity extraction
# logic has to stay in lockstep with ai_severity() in SKILL.md (frontmatter
# first, prose marker second). Keeping both pieces here means future
# invocations don't reinvent the wheel or drift from the Comment-Metadata
# Contract.

set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <project_id> <mr_iid>" >&2
  exit 2
fi

PROJECT_ID="$1"
MR_IID="$2"

glab api "projects/${PROJECT_ID}/merge_requests/${MR_IID}/discussions" --paginate \
  | jq '
      # Severity extraction — frontmatter first, bolded prose marker as
      # legacy fallback. Mirrors ai_severity() in SKILL.md; change both
      # sides together if the metadata contract evolves.
      def extract_sev(body):
        (body | capture("<!-- ai-review (?<json>\\{[^}]*\\}) -->"; "g") // null) as $fm
        | if $fm then ($fm.json | fromjson | (.severity // "Unknown"))
          elif (body | test("\\*\\*Critical\\*\\*:"))   then "Critical"
          elif (body | test("\\*\\*High\\*\\*:"))       then "High"
          elif (body | test("\\*\\*Major\\*\\*:"))      then "Major"
          elif (body | test("\\*\\*Minor\\*\\*:"))      then "Minor"
          elif (body | test("\\*\\*Suggestion\\*\\*:")) then "Suggestion"
          else "Unknown" end;

      def sev_rank:
        { "Critical": 0, "High": 1, "Major": 2, "Minor": 3, "Suggestion": 4, "Unknown": 5 }[.] // 5;

      [
        .[]
        | select(.notes != null and (.notes | length) > 0)
        | .notes[0] as $n0
        | select($n0.resolvable == true and $n0.resolved == false)
        | {
            severity:      extract_sev($n0.body),
            file:          (($n0.position.new_path) // null),
            line:          (($n0.position.new_line) // null),
            discussion_id: .id,
            note_id:       $n0.id,
            snippet: (
              $n0.body
              | split("\n")
              | map(select(length > 0 and (startswith("<!-- ") | not)))
              | .[0] // ""
              | .[0:200]
            )
          }
      ]
      | sort_by([(.severity | sev_rank), (.file // ""), (.line // 0)])
    '
