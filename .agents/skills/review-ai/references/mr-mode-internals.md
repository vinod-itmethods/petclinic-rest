# MR mode internals

Read this file when a resolution step of `scripts/review-mr.sh` fails, when
you override a value it resolves, when you run MR mode with a Claude
credential, or when the CI `ai-review` job and a local run disagree.

## MR mode prerequisites

`scripts/review-mr.sh` resolves all of this. Run it (Phase 4) and read this
section only when you need to know what it resolved, or when a step of it
failed and you are reading the reason.

Before you generate the diff, extract the GitLab API parameters:

```bash
GITLAB_API_HOST=$(
  "$(git rev-parse --show-toplevel)/.agents/skills/review-ai/scripts/resolve-gitlab-api-host.sh"
)
GITLAB_URL="https://${GITLAB_API_HOST}/api/v4"
```

The resolver is ordered and deterministic:

1. `${GITLAB_API_HOST}` when explicitly set.
2. `~/.config/glab-cli/config.yml` host entries and `api_host` values,
   parsed directly so `glab` upgrade-check stderr cannot contaminate output.
3. Configured git remotes, skipping SSH transport aliases such as
   `ssh.gitlab.itmethods.com`.

The resolver validates each candidate with
`curl -sS -m 5 -o /dev/null -w "%{http_code}" "https://<host>/api/v4/version"`
before use. `2xx`, `3xx`, and `401` all prove the API host is reachable. If the
resolver finds no API host, stop and ask the operator to set `GITLAB_API_HOST` or
run `glab auth login --hostname <api-host>`.

`GITLAB_API_HOST` is a validated preference, not a hard pin: if the override
host fails validation, the resolver falls through to the config and remote
candidates. Set `GITLAB_API_VALIDATE=0` to make the override absolute.

If the resolver exits 1 on a machine whose `glab` login is healthy, do not
spend the run debugging it. Set the host explicitly and continue:

```bash
GITLAB_API_HOST=gitlab.itmethods.com
```

Then report the resolver failure so it gets fixed, and include the output of
`bash .agents/skills/review-ai/scripts/resolve-gitlab-api-host.sh --self-test`.

Name the host and the project in every API call. `glab` maps a remote to an
instance through its `ssh_host` config key, and a worker Pod's `origin` is an
ssh alias that matches nothing, so `projects/:id` and a bare `glab api` both
fail there. `PROJECT_PATH` below is `group/project` with the slash written
`%2F`:

```bash
# Get project ID
glab api --hostname "${GITLAB_API_HOST}" "projects/${PROJECT_PATH}" | jq -r '.id'
```

```bash
# Get MR metadata (IID already known from Phase 1)
glab api --hostname "${GITLAB_API_HOST}" "projects/${PROJECT_PATH}/merge_requests/${MR_IID}" | jq '{source_branch, target_branch, diff_refs}'
```

Extract `TARGET_BRANCH`, `BASE_SHA` (from `diff_refs.base_sha`), and `HEAD_SHA` (from `diff_refs.head_sha`).

```bash
# Fetch the target branch and the MR's own head; the workspace is neither
git fetch origin "+refs/heads/${TARGET_BRANCH}:refs/remotes/origin/${TARGET_BRANCH}"
git fetch origin "+refs/merge-requests/${MR_IID}/head:refs/remotes/origin/mr-${MR_IID}"
```

Use `head_sha` from `diff_refs`, not `git rev-parse HEAD`. Automation rebases
MR branches, and a local ref that has gone stale produces a head SHA GitLab
does not recognise, which makes `ai-review` post comments against positions
that no longer exist.

**On a worker, prefer what the environment already exports.** When
`GITLAB_AI_REVIEW_TOKEN` or `GITLAB_API_HOST` is set, use it and skip the
derivation. When you do fall back to the `glab` token bridge and it returns an
empty value, stop in preflight and report a missing credential.

## Environment overrides

Set `PROJECT_ID`, `TARGET_BRANCH`, `BASE_SHA`, `HEAD_SHA`, `GITLAB_API_HOST`,
or `GITLAB_AI_REVIEW_TOKEN` in the environment to skip the matching step. Read
the script before you override anything.

## Claude credential by hand

`scripts/review-mr.sh` reviews on whatever provider
`scripts/ai-review-provider.sh` resolves. A supervisor's review worker needs
nothing here: it reviews with its own agent, so a workflow whose
`actions.review` (or target `agent`) names Claude gets a Claude review. On a
laptop the script follows the credential it detects, Codex first. To review
on Claude while a Codex credential is also present:

1. Put `REVIEW_AUTH_ENV_PREAMBLE` and `REVIEW_GITLAB_ENV_PREAMBLE` in front of
   the command in the same Bash call.
2. Add `AI_REVIEW_PROVIDER=claude`, and `AI_REVIEW_MODEL=<model>` when the run
   must not use the `ai-review` default Claude model.
3. Run the trusted bootstrap with the MR IID, as SKILL.md Phase 4 "MR mode"
   gives, and end the command with `</dev/null`.

The run is complete when the last stdout line starts with `REVIEW_RESULT:`.

## MR mode in CI

The manual `ai-review` and `claude-assist` CI jobs run the Dagger shell of
the same library (`engineering/dagger-modules`, `ai-review` module, pinned in
`project.json`). The `ai-review` job runs `npx nx run @reign/source:ai-review`,
which calls `review-all-and-comment` under the `.dagger-nx` template, with
`--api-key=env:OPENAI_API_KEY` and the MR values from the `CI_*` variables. It
uses the same excludes and prompt files as `scripts/review-mr.sh`.

Never run that target from this skill. When the job and a local run disagree,
compare the module ref in `project.json` with the `tools/gotools` pin.
