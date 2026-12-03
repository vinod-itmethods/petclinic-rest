---
name: review-ai
description: "Run the ai-review binary code and security review for one GitLab MR or one branch. MR mode posts findings, labels, and the description update to GitLab and prints a REVIEW_RESULT line. Branch mode shows the findings in the terminal and applies the fixes the user picks. Use this skill whenever the user asks for an AI review, an ai-review run, or a Codex or Claude review of one MR or branch, even when they only say 'review !82 with AI', and whenever a supervisor dispatch or /review-auto needs a REVIEW_RESULT line. Use /auto-review for many MRs at once, and /code-review or /security-review for a chat-only review of the current diff."
---

# review-ai

Run the AI review on the host with the `ai-review` binary and inject the compliance prompts from `.ai-review/`. The binary runs the Codex or Claude CLI from `PATH` and starts no Dagger engine. MR mode and branch mode both use it. [The binary](#the-binary) says where it comes from, and [MR mode in CI](references/mr-mode-internals.md#mr-mode-in-ci) covers the CI jobs that run the same library through Dagger.

**Use `glab` for every GitLab call.** This project is on GitLab, and `gh` (GitHub CLI) cannot reach it.

**A GitHub pull request goes only through `scripts/review-pr.sh`.** A Factory worker reviewing a GitHub pull request holds no GitHub token. The script and `ai-review` reach GitHub only through the repository's Reign Gateway route, with the run's Gateway credential. Never call `gh` or `api.github.com` for a review, and never pass a GitHub token.

**Run `glab api ...` as a bare command.** The Bash tool captures stdout directly, so a shell variable assignment such as `VAR=$(glab api ...)` adds nothing. The only exception is the GitLab-token bridge in Phase 2 Step 3, which puts the token into `GITLAB_AI_REVIEW_TOKEN` for one command. Do not echo that value.

**Platform:** macOS (Keychain-assisted) or Linux/WSL (env-var-driven with `glab` fallback). The credential bootstrap resolves AI provider credentials from `${CODEX_HOME:-~/.codex}/auth.json`, macOS Keychain (`security` CLI), or environment variables. The CLI that `ai-review` runs reads the credential from its environment. The skill passes no credential flag. MR-mode GitLab writes resolve the token in the order Phase 2 Step 3 gives. If none are present, the first-run bootstrap message of Phase 2 Step 4 lists both `security add-generic-password` (macOS), `glab auth login`, and `export` / `~/.envrc` (Linux) options.

**Local/branch mode guard:** In local and branch modes, make no GitLab API write: no post, no comment, no description update, and no label change. Show the findings in the terminal only. Only MR mode writes to GitLab, and there `ai-review review-all` makes every write itself.

**Bash guard:** In a worktree-isolated session, which is every supervisor-dispatched worker, read `references/bash-guard.md` before Phase 2.

Substitute `<SCRATCHPAD>` with the session scratchpad directory the harness
gave you, and use it for every script and log file in the run. A fixed
`/tmp/<name>` races: Coder puts several workers on one host, and two workers
writing the same path overwrite each other mid-run. When the harness gives you
no scratchpad, create one with `mktemp -d` and reuse that directory for the
whole run.

Run scripts with `bash` on both platforms. The scripts here are plain POSIX,
and Coder images do not all ship `zsh`.

## Flow

```dot
digraph ai_review {
    /* Phase 1: Target Selection */
    start -> has_arg;
    has_arg -> parse_target [label="yes, auto-detect"];
    has_arg -> ask_target [label="no"];
    ask_target -> parse_target;

    /* Phase 2: Credential Bootstrap — multi-provider resolution */
    parse_target -> detect_creds;
    detect_creds -> have_codex_auth;
    have_codex_auth -> set_provider_codex [label="yes"];
    have_codex_auth -> have_codex_key [label="no"];
    have_codex_key -> set_provider_codex [label="yes"];
    have_codex_key -> have_claude_oauth [label="no"];
    have_claude_oauth -> set_provider_claude [label="yes"];
    have_claude_oauth -> have_anthropic_key [label="no"];
    have_anthropic_key -> set_provider_claude [label="yes"];
    have_anthropic_key -> bootstrap_msg [label="no"];
    bootstrap_msg -> ask_setup_done;
    ask_setup_done -> detect_creds [label="Done, re-check"];
    ask_setup_done -> abort [label="Abort"];
    set_provider_codex -> check_gitlab [label="MR mode"];
    set_provider_claude -> check_gitlab [label="MR mode"];
    set_provider_codex -> creds_ready [label="branch mode"];
    set_provider_claude -> creds_ready [label="branch mode"];
    check_gitlab -> ask_gitlab_fix [label="missing"];
    check_gitlab -> creds_ready [label="found"];
    ask_gitlab_fix -> auto_gitlab [label="Fix it for me"];
    ask_gitlab_fix -> abort [label="Abort"];
    ask_gitlab_fix -> check_gitlab [label="I'll do it myself"];
    auto_gitlab -> gitlab_ok;
    gitlab_ok -> creds_ready [label="yes"];
    gitlab_ok -> gitlab_manual [label="failed"];
    gitlab_manual -> check_gitlab [label="user retries"];

    /* Phase 3: Diff Generation (branch mode only) */
    creds_ready -> is_mr;
    is_mr -> review_mr_sh [label="yes"];
    is_mr -> prepare_branch_review [label="no"];
    prepare_branch_review -> diff_empty;
    diff_empty -> no_changes [label="exit 3"];
    no_changes -> summary;

    /* Phase 4: MR mode */
    review_mr_sh -> mr_summary -> output_review_result_line;
    output_review_result_line -> standalone_handoff;
    standalone_handoff -> has_threads [label="standalone, fixes not excluded"];
    standalone_handoff -> mr_exit [label="orchestrated or review-only"];
    has_threads -> ask_review_mr [label="yes"];
    has_threads -> mr_exit [label="no"];
    ask_review_mr -> mr_exit [label="No"];

    /* Phase 4: branch mode, one review after the other */
    diff_empty -> ai_code_review [label="exit 0"];
    ai_code_review -> ai_security_review -> merge_findings;

    /* Phase 5: Interactive Findings (local/branch only) */
    merge_findings -> has_findings;
    has_findings -> no_findings [label="none"];
    has_findings -> present_by_severity [label="yes"];
    present_by_severity -> ask_which_finding;
    ask_which_finding -> show_detail [label="finding #N"];
    show_detail -> ask_fix_or_skip [label="current branch"];
    show_detail -> ask_which_finding [label="named branch"];
    ask_fix_or_skip -> record_decision;
    record_decision -> ask_which_finding [label="more"];
    ask_which_finding -> check_fixes [label="Done"];

    /* Phase 6: Apply Fixes */
    check_fixes -> done_nofixes [label="none, or named branch"];
    check_fixes -> group_by_file [label="yes"];
    group_by_file -> dispatch_subagent;
    dispatch_subagent -> more_files;
    more_files -> dispatch_subagent [label="yes, sequential"];

    /* Phase 7: Cleanup & Summary */
    more_files -> cleanup [label="no"];
    done_nofixes -> cleanup;
    cleanup -> summary;
}
```

## Phase 1: Target Selection

The skill accepts input in several forms:
- `/review-ai https://gitlab.example.com/group/project/-/merge_requests/82` → MR mode
- `/review-ai !82` → MR mode (short reference)
- `/review-ai https://github.com/owner/repo/pull/42` → MR mode on a GitHub pull request (`scripts/review-pr.sh`)
- `/review-ai feature/my-branch` → Named branch mode
- `/review-ai` (no argument) → AskUserQuestion to select mode

**Optional provider override.** An extra trailing `claude` or `codex` token pins the provider for this run (Phase 2 still verifies that credentials are present for the chosen side):
- `/review-ai !82 claude` → MR mode, force Claude even if Codex auth is present
- `/review-ai feature/my-branch codex` → named-branch mode, force Codex

This exists because a user who installed `codex login` once should not stay on Codex forever when their mental model is still Claude. The override gives them a per-run escape hatch without re-editing credentials. Set `REVIEW_PROVIDER_OVERRIDE` from the token (or leave it unset). Phase 2 uses it.

**Auto-detection logic:**
1. If the last argv token is `claude` or `codex` → strip it, save as `REVIEW_PROVIDER_OVERRIDE`.
2. If the remaining input contains `merge_requests` or starts with `!` followed by digits → MR mode. A `https://github.com/<owner>/<repo>/pull/<n>` URL is MR mode on GitHub.
3. If the remaining input matches a known branch name (`git branch -a --list '*<input>*'`) → Named branch mode.
4. Otherwise → ask the user.

When the user gives no argument or auto-detection fails, check if the current branch has an open MR before asking:

```bash
glab api --hostname "$GITLAB_API_HOST" "projects/${PROJECT_PATH}/merge_requests?source_branch=$(git branch --show-current)&state=opened" | jq '.[0] // empty | {iid, web_url}'
```

`GITLAB_API_HOST` and `PROJECT_PATH` are the values [MR mode prerequisites](references/mr-mode-internals.md#mr-mode-prerequisites) resolves. This direct API call is more reliable than `glab mr view` or `glab mr list --json`, which may fail silently.

**If a current MR exists** (e.g., !82 on branch `ca/ai-review-skills`), present it as the default first option:

```
AskUserQuestion:
  question: "What do you want to review?"
  header: "AI Review"
  options:
    - label: "Current MR (!{IID})"
      description: "Review MR for branch {current_branch} (Recommended)"
    - label: "Different MR"
      description: "Paste a different MR URL or !IID"
    - label: "Current branch (local)"
      description: "Review locally without posting to GitLab"
  multiSelect: false
```

**If no MR exists** for the current branch, fall back to the generic options:

```
AskUserQuestion:
  question: "What do you want to review?"
  header: "AI Review"
  options:
    - label: "MR"
      description: "Review a GitLab merge request (paste URL or !IID next)"
    - label: "Current branch"
      description: "Review uncommitted and committed changes on the current branch vs main"
    - label: "Named branch"
      description: "Review a specific branch (type the branch name next)"
  multiSelect: false
```

**Follow-up after selection:**
- If the user selects **Current MR (!{IID})**, proceed directly to Phase 2 with that MR IID — no further input needed.
- If the user selects **Different MR** or **MR**, accept the next message as a URL or `!IID`.
- If the user selects **Current branch (local)** or **Current branch**, proceed immediately — no further input needed.
- If the user selects **Named branch**, accept the next message as the branch name.

## Phase 2: Credential Bootstrap

The review scripts pick the provider and the model themselves, with `scripts/ai-review-provider.sh`, in this order: `AI_REVIEW_PROVIDER` and `AI_REVIEW_MODEL`; else the agent a supervisor dispatched the worker with (`REIGN_FACTORY_HARNESS_AI_BINARY` and `REIGN_FACTORY_HARNESS_AI_MODEL`, which for a review worker come from the workflow's `actions.review`, else the target's `agent`); else the first credential this table finds. They pass `--model` only when one of those names a model; otherwise `ai-review` applies its own default for the provider. Before `ai-review` starts, it checks that the chosen provider's CLI has a credential in the environment or on disk. When there is none, it exits 1 and names what is missing. Resolve one provider with this table, and put its credential into the environment of the review command:

| Priority | Credential (first source -> fallback) | Resolved |
|---|---|---|
| 1 | `${CODEX_HOME:-$HOME/.codex}/auth.json` exists | `REVIEW_PROVIDER=codex`, nothing to export |
| 2 | env `CODEX_API_KEY` or `CODEX_ACCESS_TOKEN` -> Keychain `openai-api-key` | `REVIEW_PROVIDER=codex`, export the Keychain key as `CODEX_API_KEY` |
| 3 | Keychain `claude-oauth-token` -> env `CLAUDE_CODE_OAUTH_TOKEN` | `REVIEW_PROVIDER=claude`, export the Keychain token as `CLAUDE_CODE_OAUTH_TOKEN` |
| 4 | Keychain `anthropic-api-key` -> env `ANTHROPIC_API_KEY` | `REVIEW_PROVIDER=claude`, export the Keychain key as `ANTHROPIC_API_KEY` |
| - | none of the above | render the bootstrap message below, AskUserQuestion, re-enter Phase 2 |

`OPENAI_API_KEY` alone does not resolve Codex. `codex exec` ignores it, and `ai-review` refuses a run whose only Codex credential is `OPENAI_API_KEY`. When that is all the shell has, export the same value as `CODEX_API_KEY`.

The GitLab token does not depend on the provider. Step 3 checks it on its own.

Phase 2 has four steps. Read [Phase 2 steps](references/credential-setup.md#phase-2-steps) now and follow Steps 1 to 4:

1. Step 1 runs `bash <SKILL_DIR>/scripts/detect-credentials.sh` in its own Bash call.
2. Step 2 resolves the tokens `REVIEW_PROVIDER`, `REVIEW_AUTH_ENV_PREAMBLE`, and `REVIEW_PROVIDER_ENV` that Phase 4 uses.
3. Step 3 runs `bash <SKILL_DIR>/scripts/check-gitlab-token.sh` in MR mode on a GitLab merge request and resolves `REVIEW_GITLAB_ENV_PREAMBLE`. Skip it for a GitHub pull request: no GitLab token is involved, and `scripts/review-pr.sh` checks the Gateway route and the run credential itself.
4. Step 4 shows the first-run bootstrap message when no credential resolves.

`<SKILL_DIR>` is the directory of the copy of this file you read. On a worker that is the trusted copy (see Phase 4 "MR mode"), never the MR workspace. In a laptop checkout it is `.agents/skills/review-ai`.

When Phase 2 resolves a provider, print `[review-ai] using <provider> (<source>)`, for example `[review-ai] using codex (auth file)`, in a message of its own before you run any Phase 3 or Phase 4 command.

When no Codex or Claude credential resolves and no operator is attached, stop in Phase 2 before any script runs. Say in words that no Codex or Claude credential was found, and end with the no-credential result line from the Error Handling table in `references/errors-and-permissions.md`.

## Phase 3: Diff Generation

In branch mode, read `references/branch-mode.md` now and follow it through Phase 7.

In MR mode, `scripts/review-mr.sh` resolves the GitLab API host, the project, and the MR metadata. Read [MR mode prerequisites](references/mr-mode-internals.md#mr-mode-prerequisites) only when you need to know what it resolved, or when a step of it failed.

### Diff commands by target mode

| Target | Diff command |
|--------|-------------|
| MR | `scripts/review-mr.sh` runs `git diff "$BASE_SHA" "$HEAD_SHA"` |
| Current branch | `scripts/prepare-branch-review.sh` runs `git diff main...HEAD` |
| Named branch | `scripts/prepare-branch-review.sh <branch>` runs `git diff main..."$REVIEW_REF"` |

## Phase 4: Review Execution

### The binary

Every review command in this phase runs `ai-review` from `PATH`. Check it
first:

```bash
command -v ai-review
```

The command prints a path when the binary is installed. When it prints
nothing, run `forge setup` in the checkout and check again.
`scripts/review-mr.sh` makes the same check and stops with
`REVIEW_RESULT: error=ai_review_missing`.

| Where | Source of the binary |
|---|---|
| Laptop | `forge setup` installs the `tools/gotools` pin into the checkout's `bin/`, and mise puts `bin/` on `PATH` |
| Worker image | `/usr/local/bin/ai-review` |
| Upstream | the `go/ai-review` library in `engineering/modules` |

`ai-review` exports `git archive HEAD` of `--source` into a temp directory,
minus the paths the `--exclude` flags name, and runs the CLI there. The
scripts default to `--sandbox read-only`. The Factory worker image explicitly
sets `AI_REVIEW_SANDBOX=bypass`. The review scripts apply that setting to
Codex, whose operating-system sandbox cannot start inside the worker pod.
Claude always uses `--sandbox read-only`, which restricts it to `Read`,
`Grep`, and `Glob` without starting an operating-system sandbox. Codex bypass
grants the reviewer the worker account's filesystem and command access,
including its mounted credentials; use it only within that trusted worker
boundary. A sandbox failure never selects bypass automatically.

The export omits `.git`, ignored files, and untracked files. In read-only
mode, the sandbox blocks writes and allows reads of the account's home, so
the model can read the CLI credential and every file the review account can
read. A host run therefore trusts the MR author.

**Authors outside the team.** No trusted-author gate exists on review
dispatch, so a supervisor still reviews their MR on the host with the bot's
credentials. Review such an MR with the CI `ai-review` job, which runs in a
container that holds only the review credential. Treat a change to `.agents/`
from such an author as work for a human.

Every host review passes `--provider`, and `--model` when one is configured,
from `scripts/ai-review-provider.sh`, in the order Phase 2 gives. On a
supervisor-dispatched review worker that is the worker's own agent: whatever
the workflow names in `actions.review`, or else the target's `agent`, is the
provider and the model of its `ai-review` call. A Claude-only Factory
therefore reviews on Claude. An agent that names no model passes no
`--model`, so `ai-review` applies its own default for the provider and an
unchanged deployment keeps the review model it has. A specific review model,
such as Astra, Opus, or Fable, is opt-in: name it in `actions.review`, for
example `actions.review: { harness: codex, model: gpt-6-astra }`.
`ai-review` still runs Codex at medium reasoning effort; it has no effort flag
yet.

The `--exclude` flags hide repo-local state directories and `docs/` from the
model, and keep `docs/governance.md` for the compliance prompts. A `!` entry
re-includes a path an earlier entry excluded. To change the list:

1. Edit `scripts/ai-review-flags.sh`. `scripts/review-mr.sh` and
   `scripts/ai-review-branch.sh` source it.
2. Make the same change in the `args` of the CI `ai-review` target in
   `project.json`. That target runs through Dagger and cannot read the file.

No review script names a provider or a model of its own. The manual CI
`ai-review` job runs the Dagger module's own provider and model.

End every review command with `</dev/null`. A TTY-supervising harness, such as
the forge CLI's agent loop wrapper of `/auto-review`, otherwise leaves the CLI
waiting on a terminal.

### Passing flags to a branch-mode target

The `ai-review:code` and `ai-review:security` targets are `nx:run-commands`
targets whose `command` runs `scripts/ai-review-branch.sh code` or
`scripts/ai-review-branch.sh security`. The wrapper runs `ai-review code-review`
or `ai-review security-review` with the resolved provider and model, the
shared flags, the prompt file, and `--diff "$REVIEW_DIFF"`, then every
argument Nx appends after `--`. Pick the provider with `AI_REVIEW_PROVIDER`
in the command's environment:

```bash
AI_REVIEW_PROVIDER=claude REVIEW_DIFF="$REVIEW_DIFF" npx nx run @reign/source:ai-review:code -- --json-output </dev/null
```

When `REVIEW_SOURCE` is set, the wrapper passes it as `--source`. The
wrapper prints the provider, the model, and what chose them on stderr.

A later flag of the same name wins in the `ai-review` flag parser, so a
trailing `--model` overrides the resolved one. Prefer `AI_REVIEW_MODEL` in
the environment: a trailing `--provider` without a matching `--model` leaves
the resolved model of the other provider, which the adapter rejects. To check
which flags reached the binary, read the command line Nx prints before the
run. The appended flags are at the end.

### MR mode

Run `scripts/review-mr.sh` with the MR IID, or `scripts/review-pr.sh` with a
GitHub pull request URL, through the trusted bootstrap below. Each resolves
everything the run needs and runs `ai-review review-all`.

**Run the review scripts from a default-branch copy outside the workspace.**
A worker's workspace can hold what the MR author wrote, and the Pod mounts the
bot GitLab token and the AI credential beside it. Executing a script out of
that checkout would run author-supplied code with those credentials.
Materialize the scripts from the workflow target into a directory outside the
workspace first, and run them there.

The workspace stands on the lease branch the dispatch named, not on the MR, so
`review-mr.sh` fetches `refs/merge-requests/<iid>/head`, refuses a sha the API
did not name, and reviews that revision.

Write the bootstrap once:

```bash
cat > <SCRATCHPAD>/review-ai-trusted.sh <<'EOF'
set -u
DEFAULT="${REVIEW_TRUSTED_REF:-origin/${REIGN_FACTORY_HARNESS_TARGET_BRANCH:-main}}"
git fetch --quiet origin "${DEFAULT#origin/}" || true
TRUSTED="$(mktemp -d)"
for f in review-mr.sh review-pr.sh github-gateway.sh resolve-gitlab-api-host.sh ai-review-flags.sh ai-review-provider.sh detect-credentials.sh review-prompt.sh; do
  if ! git show "$DEFAULT:.agents/skills/review-ai/scripts/$f" >"$TRUSTED/$f" 2>/dev/null; then
    echo "review-ai: $DEFAULT carries no $f" >&2
    echo "REVIEW_RESULT: error=review_script_untrusted"
    exit 0
  fi
done
case "$1" in
https://github.com/*/pull/*) exec bash "$TRUSTED/review-pr.sh" "$1" ;;
*) exec bash "$TRUSTED/review-mr.sh" "$1" ;;
esac
EOF
```

Then run it with the MR IID, or the pull request URL, as its only argument:

```bash
bash <SCRATCHPAD>/review-ai-trusted.sh 82
bash <SCRATCHPAD>/review-ai-trusted.sh https://github.com/acme/widgets/pull/42
```

It fails closed with `REVIEW_RESULT: error=review_script_untrusted` when the
default branch carries no such script, so a run never silently falls back to
the workspace copy. `review-mr.sh` refuses the workspace copy from its own
side too, whenever `REIGN_WORKER_GITLAB_TOKEN_FILE` names a mounted worker
token, and `review-pr.sh` does whenever `REIGN_WORKER_RUN_CREDENTIAL_FILE`
names a mounted run credential.

The trusted ref is the workflow target branch: `REIGN_FACTORY_HARNESS_TARGET_BRANCH`, which the
supervisor sets on every worker, or `main` on a laptop run.
`REVIEW_TRUSTED_REF` names a different trusted ref. Use it while a change to
these scripts is still unmerged, because the target branch does not carry it yet
and the run would otherwise stop on `review_script_untrusted`. Point it only
at a ref the team wrote.

The run is complete when the script prints its one `REVIEW_RESULT:` line on
stdout. It prints that line on every exit path, including a failure before the
review. Forward the line as the last line of your final message, on success
and on every error ending. The `Code:` and `Security:` lines of `ai-review` and
its diagnostics go to stderr and to the run log.

**Read this SKILL.md from the trusted copy.** The dispatch prompt
materializes `.agents/skills/review-ai` from
`${REVIEW_TRUSTED_REF:-origin/$REIGN_FACTORY_HARNESS_TARGET_BRANCH}` into
`$HOME/.reign/trusted/$REIGN_FACTORY_HARNESS_ISSUE_ID` and names that copy. The
workspace copy is the MR author's. A ref that lacks the skill fails closed with
`REVIEW_RESULT: error=review_skill_untrusted`.

**What this does not cover.** MRs from authors outside the team.
[The binary](#the-binary) gives the rule for them.

**A handled failure exits 0.** The supervisor reads a non-zero exit as a
crashed worker: it preserves the deterministic MR workspace for forensics, the
next tick's `Acquire` answers `AlreadyHeld`, and the MR strands. The
`REVIEW_RESULT: error=<reason>` line is what records the failure, and the clean
exit is what releases the workspace for the bounded retry.

The script resolves what the run needs and asks nothing, which is what lets one
command work on a laptop, on a Coder box, and inside a worker Job with no
operator attached:

- **The binary**, checked on `PATH` before any GitLab call.
- **GitLab API host** through `scripts/resolve-gitlab-api-host.sh`.
- **Project id and MR metadata** through
  `glab api --hostname <host> projects/<group%2Fproject>`. A worker Pod's
  `origin` is an ssh alias that `glab` cannot map to an instance, so
  `projects/:id` and a bare `glab api` both fail there. Naming the host and the
  encoded project path keeps one form working everywhere.
- **The GitLab token** from `$GITLAB_AI_REVIEW_TOKEN`, then the worker mount
  `$REIGN_WORKER_GITLAB_TOKEN_FILE`, then the `glab` login. A worker Pod has
  the mount, and `glab config get token` reads nothing back there even though
  the harness logged `glab` in with that same token. It proves the token
  against `projects/<path>` before the review starts (Phase 2 Step 3 says
  why), and exports it as `GITLAB_AI_REVIEW_TOKEN`, which
  `ai-review review-all` reads.
- **The diff and the MR-head worktree**, inside one directory `mktemp -d`
  makes for the run. Pass `REVIEW_RUN_DIR` to put them somewhere you can read
  afterwards.
- **The provider and the model** through `scripts/ai-review-provider.sh`,
  before any GitLab call. The script logs
  `review-mr: provider=<p> model=<m> (<what chose it>)` on stderr.

The script reads no AI credential itself. When the chosen CLI finds none,
`ai-review` exits 1, and the script prints `REVIEW_RESULT: error=review_failed`
and the tail of the run log. When nothing names a provider and the machine
holds no Codex or Claude credential, it stops before any GitLab call with the
no-credential result line from the Error Handling table in
`references/errors-and-permissions.md`.

### GitHub pull requests

`scripts/review-pr.sh` is the GitHub counterpart of `review-mr.sh` and reuses
its functions. It needs the worker's Gateway environment, and it stops with a
`REVIEW_RESULT: error=` line when the environment is missing:

- `REIGN_GATEWAY_CODE_HOST_API_URL` is the Gateway route of the repository's
  GitHub API.
- `REIGN_WORKER_RUN_CREDENTIAL_FILE` holds the run credential. One key serves
  every route of the worker's grant. The script sends it to curl on stdin,
  never in argv.
- `REIGN_GATEWAY_CA_FILE` is optional and names the CA that verifies Gateway.
  It defaults to the platform trust bundle at `/etc/reign/trust/ca-bundle.crt`
  when the runtime mounts one.

It reads the pull request through the route, and fetches its head branch
through the worker's Gateway Git remote. It reviews only same-repository pull
requests and diffs from the merge base, as GitHub does. Then it runs
`ai-review review-all --code-host github`. The binary posts to the pull
request through the same route:

- one `COMMENT` review per finding;
- review replies;
- marker comments;
- labels;
- the description block.

The route cannot resolve a thread or edit a comment. So a resolution is a
reply that carries the resolution marker, and a changed summary is a new
comment that supersedes the old one.

Read [Environment overrides](references/mr-mode-internals.md#environment-overrides) before you set a value the script resolves, and [Claude credential by hand](references/mr-mode-internals.md#claude-credential-by-hand) when the run must use a Claude credential.

**A run with no operator attached never asks a question.** A supervisor
dispatches a worker with nobody to answer `AskUserQuestion`, so every
`AskUserQuestion` in this skill is interactive-only. When the session has no
user, print the reason and emit the failure form of the contract line, then
stop:

```text
REVIEW_RESULT: error=<reason>
```

The script does this for every condition it checks. Use the same shape for
anything you meet outside it.

**Progress feedback:** Inform the user before starting: "Running the code and security reviews with ai-review. This takes several minutes. ai-review posts comments, summary, labels, and the description update directly to the MR."

When the `REVIEW_RESULT:` line appears, continue to the MR mode summary in Phase 7. `ai-review` has already posted the comments, summary, labels, and description update, so post nothing yourself.

### Error handling: review fails

`ai-review` exits 1 and prints the reason on stderr when a review cannot run:
a missing credential (it names the variable or the `auth.json` path), an
unreadable diff or prompt file, or a CLI failure. In MR mode the script turns
that into `REVIEW_RESULT: error=review_failed` and prints the tail of the run
log. For failures after the review starts, it also posts a diagnostic note on
the MR containing up to 20 final output lines, capped at 2000 characters.
The note strips known environment and on-disk credentials, bearer tokens,
credential assignments, token prefixes, and URLs before truncation. Provider
text is indented to prevent GitLab quick actions. If sanitizing or posting
fails, the script reports that on stderr and preserves the failure result.
Report the reason and suggest a manual retry. Do not attempt automatic
retry. Put the report and the retry advice before the `REVIEW_RESULT: error=<reason>`
line, which stays the last line of your final message.

**Timeout guidance:** If a review has not returned after 20 minutes, stop waiting. Report it to the user as stuck and suggest a manual retry.

## Phase 7: Cleanup & Summary

### Final summary

In MR mode, the summary is short because `ai-review` handles all posting:

```
## AI Review Complete (MR Mode)

### Review
- **Engine:** `ai-review` binary from the `tools/gotools` pin (host CLI)
- **Target:** !{MR_IID}
- **Scope:** review-all (code + security + posting)

### Result
ai-review posted comments, summary, labels, and description update to the MR.
Check the MR for results.
```

### Structured output for orchestration

`ai-review review-all` emits the canonical summary as the **last line** of its stdout, and `scripts/review-mr.sh` prints it as its only stdout line:

```
REVIEW_RESULT: critical=N high=N major=N minor=N suggestion=N unknown=N threads=N
```

Forward that line verbatim. `/review-auto` parses it for its stop or continue decision. Do not re-count threads or re-implement the approval policy. `ai-review` computes the line after both reviews finish posting, in `review/severity.go` of the `ai-review` module (`ClassifyForApproval`, `UnresolvedFindingsCount`, `FormatReviewResult`), so it matches the label `ai-review` applies.

On a failure the line has this shape:

```
REVIEW_RESULT: error=<reason>
```

For example, `error=fetch_failed` from `ai-review` or `error=empty_diff` from the script. The script prints the reason in words on stderr just before it. Treat any `error=*` form as blocking, because nothing verified the approval state.

Read `references/approval-policy.md` when you need the approval policy behind the label, the comment metadata format, the diff scope and accepted-risk rules, or a display list of unresolved findings.

### Optional remediation handoff

After the MR mode summary, return to the calling workflow when invoked by an
orchestrator. Also exit when the user requested review only or excluded fixes.
Do not load a remediation skill or ask to expand the task in these cases.

For a standalone request that leaves follow-up work open, offer remediation
only when unresolved threads remain:

Read the `threads=N` field from the `REVIEW_RESULT` line. That count is already authoritative, so do not query the discussions API again. If the line is an `error=*` variant, treat `N` as unknown-but-nonzero and proceed to the handoff below (fail closed).

If the count is **> 0**, present the handoff:

```
AskUserQuestion:
  question: "There are {N} unresolved threads on !{MR_IID}. Address them now?"
  header: "Review MR"
  options:
    - label: "Yes — run /review-mr"
      description: "Read threads, fix issues, respond, and resolve"
    - label: "No — done"
      description: "I'll address them later"
  multiSelect: false
```

If "Yes", invoke `/review-mr !{MR_IID}`. If "No" or no unresolved threads, exit.

## Scripts

All scripts live in `scripts/`. The `test` target of the `agent-skills` Nx
project runs every `test-*.sh` script and the `--self-test` of
`resolve-merge-base.sh`, `github-gateway.sh` and `github-ci-status.sh`.

| Script | What it does | Called by |
|---|---|---|
| `review-mr.sh` | Runs one MR-mode review and prints the `REVIEW_RESULT` line | this skill, Phase 4 "MR mode" |
| `review-pr.sh` | Runs one review of a GitHub pull request through the Gateway route and prints the `REVIEW_RESULT` line | this skill, Phase 4 "GitHub pull requests" |
| `github-gateway.sh` | Calls a GitHub repository's REST API through its Gateway route with the run credential | `review-pr.sh`, `github-ci-status.sh`, land `open-pr.sh`, review-mr GitHub scripts |
| `github-ci-status.sh` | Prints a GitHub branch's CI state from its check runs and commit statuses | land skill, review-mr skill |
| `resolve-gitlab-api-host.sh` | Prints the GitLab API host | `review-mr.sh`, `check-gitlab-token.sh`, review-auto preflight |
| `ai-review-flags.sh` | Holds the exclude flags | `review-mr.sh`, `ai-review-branch.sh` |
| `ai-review-provider.sh` | Resolves the provider, and the model when one is configured, of every review | `review-mr.sh`, `ai-review-branch.sh` |
| `ai-review-branch.sh` | Runs one branch-mode review | the `ai-review:code` and `ai-review:security` targets in `project.json` |
| `detect-credentials.sh` | Prints which AI credentials exist | this skill, Phase 2 Step 1 |
| `check-gitlab-token.sh` | Prints the GitLab token source and whether it works | this skill, Phase 2 Step 3 |
| `prepare-branch-review.sh` | Prints `REVIEW_REF`, `REVIEW_SOURCE`, and `REVIEW_DIFF` for branch mode | this skill, Phase 3 |
| `list-unresolved.sh` | Lists unresolved AI findings for display | this skill, Phase 7 |
| `list-unanchored.sh` | Lists AI findings that carry no diff position | review-mr skill, its `github-pr-state.sh` |
| `resolve-merge-base.sh` | Prints the merge base a shallow clone diffs against | review-mr skill |
| `with-clean-gate-env.sh` | Runs a gate without the worker dispatch variables | review-mr skill |
| `ensure-node-modules.sh` | Installs `node_modules` so Nx can start | review-mr skill, auto-task skill, rebase-stack `references/validation.md` |

## Errors and permissions

Read `references/errors-and-permissions.md` at startup to check the Bash permissions, and again when a command fails or prints `REVIEW_RESULT: error=<reason>`.
