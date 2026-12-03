# Errors and permissions

Read this file at startup to check the Bash permissions, and again when a
command fails or prints `REVIEW_RESULT: error=<reason>`.

## Permission Matrix

| Agent | Read | Grep | Glob | Agent | Bash | Edit/Write |
|-------|------|------|------|-------|------|------------|
| **Orchestrator** | yes | yes | yes | yes | yes (glab, ai-review, npx, git) | no |
| **Fix subagents** | yes | yes | yes | no | no | Edit only |

## Error Handling

| Error | Response |
|-------|----------|
| OAuth token missing | Show setup instructions, AskUserQuestion (Done — verify it / Abort) |
| GitLab token missing | AskUserQuestion (Fix it for me / I'll do it myself / Abort). `glab auth status --hostname "$GITLAB_API_HOST" -t` counts as present when it exposes a token |
| Keychain returns hex instead of plaintext | Token has embedded newline — instruct user to delete and re-add on one line |
| glab not installed / not authenticated | Show `brew install glab` or `glab auth login` instructions |
| `REVIEW_RESULT: error=no_credential` | Phase 2 found no Codex or Claude credential and no operator was attached, so the run stopped before any script. `review-mr.sh` prints the same line when nothing names a provider (`AI_REVIEW_PROVIDER`, the worker's `REIGN_FACTORY_HARNESS_AI_BINARY`) and `detect-credentials.sh` finds no credential. Set up a credential as `credential-setup.md` describes, then run again |
| `REVIEW_RESULT: error=ai_review_provider_unknown` | `AI_REVIEW_PROVIDER`, or the worker's AI CLI in `REIGN_FACTORY_HARNESS_AI_BINARY`, names neither `claude` nor `codex`, the two providers `ai-review` has. Set `AI_REVIEW_PROVIDER` to one of them, or point the workflow's `actions.review` at a supported harness |
| `REVIEW_RESULT: error=ai_review_missing` or `command -v ai-review` prints nothing | Run `forge setup` in the checkout. It installs the `tools/gotools` pin into `bin/`, which mise puts on `PATH` |
| `prepare-branch-review.sh` exits 3 | The branch has no changes against `main`. The script already removed its worktree. Report "No changes to review" and exit |
| `REVIEW_RESULT: error=empty_diff` | The MR head has no changes against its diff base. Report "No changes to review" and exit |
| `REVIEW_RESULT: error=no_mr_iid` | The script got no argument. Pass the MR IID |
| `REVIEW_RESULT: error=ai_review_flags_missing` or `error=ai_review_provider_missing` | `ai-review-flags.sh` or `ai-review-provider.sh` is not beside `review-mr.sh`. Run the trusted bootstrap, which copies the files together |
| `REVIEW_RESULT: error=glab_missing` or `error=jq_missing` | Install the tool the reason names and run again |
| `REVIEW_RESULT: error=not_a_repo` | The script ran outside a git worktree. Run it from inside the repository checkout |
| `REVIEW_RESULT: error=run_dir_unwritable` | `REVIEW_RUN_DIR` names a directory the script cannot create. Unset it or point it at a writable directory |
| `REVIEW_RESULT: error=gitlab_api_host_unresolved` | Set `GITLAB_API_HOST` and run again. Report the resolver failure with its `--self-test` output |
| `REVIEW_RESULT: error=no_origin_remote` | `origin` has no URL, so the script cannot name the project. Add the `origin` remote |
| `REVIEW_RESULT: error=gitlab_api_unreadable` | The token cannot read the MR on that host, or the MR does not exist. Run `scripts/check-gitlab-token.sh` and check the IID |
| `REVIEW_RESULT: error=project_id_unresolved` | The MR response has no project id. Set `PROJECT_ID` and run again |
| `REVIEW_RESULT: error=mr_metadata_incomplete` | The MR has no target branch or diff refs yet. Wait for GitLab to compute them after a push and run again, or set `TARGET_BRANCH`, `BASE_SHA`, and `HEAD_SHA` |
| `REVIEW_RESULT: error=target_branch_unfetchable` or `error=mr_head_unfetchable` | `git fetch` from `origin` failed. Check git access to the remote, then run again. The run log has the git error |
| `REVIEW_RESULT: error=mr_head_moved` | The MR got a new head while the run started. Run again, and the next run reads the new head |
| `REVIEW_RESULT: error=no_merge_base` | No common ancestor of the target branch and the MR head after the bounded deepening. Run `git fetch --unshallow origin` and run again. If the histories are unrelated, report it |
| `REVIEW_RESULT: error=diff_failed` | `git diff` from the base to the head failed. Read the run log and report it |
| `REVIEW_RESULT: error=mr_head_uncheckable` | `git worktree add` at the MR head failed. Run `git worktree prune`, check free disk space, and run again |
| `REVIEW_RESULT: error=no_review_result` | `ai-review` exited 0 without a `REVIEW_RESULT` line. Read the run log the reason names and report it |
| `REVIEW_RESULT: error=review_failed` or `ai-review` exits 1 | Read the reason on stderr or in the run log the script names. Report it and suggest a retry. Do not attempt automatic retry |
| `codex has no credential: codex-cli reads CODEX_API_KEY and not OPENAI_API_KEY` | The shell has only `OPENAI_API_KEY`. Export the same key as `CODEX_API_KEY`, or run `codex login` |
| `claude has no credential: set ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN` | `--provider claude` reached the binary with no Claude credential in its environment. Inline `REVIEW_AUTH_ENV_PREAMBLE` in the same Bash call |
| `GITLAB_AI_REVIEW_TOKEN is empty` | `ai-review review-all` was run by hand without the token. Inline `REVIEW_GITLAB_ENV_PREAMBLE` in the same Bash call |
| MR not found / closed | Report and exit |
| Subagent fix fails | Report which finding the subagent could not fix, continue with remaining files |
| `prepare-branch-review.sh` exits 2 | The named branch resolves neither on `origin` nor locally. Report and exit |
| `REVIEW_RESULT: error=review_script_untrusted` | Either the default branch carries no such script, or the run tried the workspace copy on a worker whose Pod mounts the bot token. Materialize the scripts from `origin/main` into a directory outside the workspace and run them there |
| `REVIEW_RESULT: error=gitlab_token_missing` on a worker Pod | `glab config get token` reads nothing back there. The Pod mounts the bot token and names it in `REIGN_WORKER_GITLAB_TOKEN_FILE`, which `scripts/review-mr.sh` reads first |
| `glab` answers `no git remotes correspond to` or 404 on `projects/:id` | The remote is an ssh alias `glab` cannot map to an instance. Call `glab api --hostname <api-host> "projects/<group%2Fproject>"` |
| `unable to resolve GitLab API host` | Set `GITLAB_API_HOST` and continue; report the resolver failure with its `--self-test` output |

## Required Permissions

The following Bash permissions should exist in `.claude/settings.local.json`:

```json
{
  "permissions": {
    "allow": [
      "Bash(glab:*)",
      "Bash(ai-review:*)",
      "Bash(security:*)"
    ]
  }
}
```

| Permission | Used for |
|-----------|----------|
| `Bash(glab:*)` | GitLab CLI — MR metadata, token extraction |
| `Bash(ai-review:*)` | Review binary, code and security review |
| `Bash(security:*)` | macOS Keychain — reading cached credentials |

On startup, verify these permissions exist. If missing, warn the user:

```
Warning: Missing required Bash permissions in .claude/settings.local.json.
The following are needed for review-ai to function:
  - Bash(glab:*)      GitLab CLI access
  - Bash(ai-review:*) review binary
  - Bash(security:*)  macOS Keychain credential access

Add them via: /update-config or manually edit .claude/settings.local.json
```
