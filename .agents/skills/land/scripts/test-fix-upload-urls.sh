#!/usr/bin/env bash
# Tests for the pure rewrite/detection functions in fix-upload-urls.sh
# (the auto-fix for absolutized GitLab upload URLs, used by /land step 7
# and auto-stack Gate 7g). Network-free: sources the script and exercises
# rewrite_upload_urls / list_absolute_upload_urls on stdin/stdout only.
#
# Run:  bash .agents/skills/land/scripts/test-fix-upload-urls.sh

set -uo pipefail

# shellcheck source=fix-upload-urls.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fix-upload-urls.sh"

pass=0
fail=0

assert_rewrites_to() {
  local name="$1" input="$2" want="$3"
  local got
  got=$(printf '%s' "$input" | rewrite_upload_urls)
  if [ "$got" = "$want" ]; then
    echo "  ok  $name"
    pass=$((pass+1))
  else
    echo "  FAIL $name" >&2
    echo "    want: $want" >&2
    echo "    got:  $got" >&2
    fail=$((fail+1))
  fi
}

assert_offender_count() {
  local name="$1" input="$2" want="$3"
  local got
  got=$(printf '%s' "$input" | list_absolute_upload_urls | grep -c . || true)
  if [ "$got" = "$want" ]; then
    echo "  ok  $name -> $got offender(s)"
    pass=$((pass+1))
  else
    echo "  FAIL $name: want=$want offenders, got=$got" >&2
    fail=$((fail+1))
  fi
}

echo "== test-fix-upload-urls =="

# 1. Legacy absolute URL -> relative; alt text preserved.
assert_rewrites_to "legacy absolute -> relative" \
  '![logs trace chips](https://gitlab.itmethods.com/engineering/reign/uploads/2034f2a3becd82de93dfe542e2458d77/logs-copybtn.png)' \
  '![logs trace chips](/uploads/2034f2a3becd82de93dfe542e2458d77/logs-copybtn.png)'

# 2. ID-based absolute URL -> relative (same-project assumption; the
#    renderer regenerates the ID route from the relative form).
assert_rewrites_to "id-based absolute -> relative" \
  '![x](https://gitlab.itmethods.com/-/project/34/uploads/abc123/x.png)' \
  '![x](/uploads/abc123/x.png)'

# 3. Already-relative embed untouched.
assert_rewrites_to "relative untouched" \
  '![default](/uploads/b489d36e75eba1b78647d272c73bff1e/default.png)' \
  '![default](/uploads/b489d36e75eba1b78647d272c73bff1e/default.png)'

# 4. Non-upload absolute link untouched.
assert_rewrites_to "non-upload link untouched" \
  'See the [group roadmap](https://gitlab.itmethods.com/groups/engineering/-/roadmap).' \
  'See the [group roadmap](https://gitlab.itmethods.com/groups/engineering/-/roadmap).'

# 5. Multiple images on one line all rewritten.
assert_rewrites_to "multiple images on one line" \
  '![a](https://gitlab.itmethods.com/engineering/reign/uploads/h1/a.png) ![b](https://gitlab.itmethods.com/engineering/reign/uploads/h2/b.png)' \
  '![a](/uploads/h1/a.png) ![b](/uploads/h2/b.png)'

# 6. Prose URL (no markdown link target) untouched.
assert_rewrites_to "prose URL untouched" \
  'The file lives at https://gitlab.itmethods.com/engineering/reign/uploads/h1/a.png for now.' \
  'The file lives at https://gitlab.itmethods.com/engineering/reign/uploads/h1/a.png for now.'

# 7. Mixed description: only the absolute upload embed changes.
assert_rewrites_to "mixed description" \
  '## Screenshots

![before](https://gitlab.itmethods.com/engineering/reign/uploads/h1/ui.png)
![after](/uploads/h2/ui.png)

[roadmap](https://gitlab.itmethods.com/groups/engineering/-/roadmap)' \
  '## Screenshots

![before](/uploads/h1/ui.png)
![after](/uploads/h2/ui.png)

[roadmap](https://gitlab.itmethods.com/groups/engineering/-/roadmap)'

# 8. Detection: counts only absolute upload embeds.
assert_offender_count "detection counts offenders" \
  '![a](https://gitlab.itmethods.com/engineering/reign/uploads/h1/a.png)
![b](/uploads/h2/b.png)
![c](https://gitlab.itmethods.com/-/project/34/uploads/h3/c.png)' \
  "2"

# 9. Detection: clean description -> zero offenders.
assert_offender_count "clean description -> 0" \
  '![ok](/uploads/h1/a.png) and [roadmap](https://gitlab.itmethods.com/groups/engineering/-/roadmap)' \
  "0"

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
