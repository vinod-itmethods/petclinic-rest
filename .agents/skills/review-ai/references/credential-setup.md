# Credential Bootstrap

Credentials are resolved up-front by Phase 2 of `SKILL.md`. This reference covers one-time setup for each source the skill looks at — use it when the bootstrap message says something is missing, or when onboarding a new machine.

**Storage (macOS Keychain):** All AI-review credentials share the `ai-review` account; the service name disambiguates them.

| Keychain entry | Account (`-a`) | Service (`-s`) | Used for |
|---|---|---|---|
| Codex auth file | (not in Keychain) | — | ChatGPT subscription for Codex. Lives at `$CODEX_HOME/auth.json` when `CODEX_HOME` is set, otherwise `~/.codex/auth.json`. |
| OpenAI API key | `ai-review` | `openai-api-key` | Codex with pay-per-token auth, exported as `CODEX_API_KEY`. |
| Claude OAuth | `ai-review` | `claude-oauth-token` | Claude via subscription OAuth. |
| Anthropic API key | `ai-review` | `anthropic-api-key` | Claude with pay-per-token auth. |
| GitLab token | `ai-review` | `gitlab-token` | GitLab API access in MR mode (provider-agnostic fallback when `GITLAB_AI_REVIEW_TOKEN` and `glab` are unavailable). |

The `ai-review` binary runs the Codex or Claude CLI on the host and passes its own environment through. Each CLI reads its credential from there, and the binary checks before it starts that the chosen provider has one:

| Provider | The binary accepts | Missing credential error names |
|---|---|---|
| `codex` | `CODEX_API_KEY`, `CODEX_ACCESS_TOKEN`, or a readable `${CODEX_HOME:-$HOME/.codex}/auth.json` | `CODEX_API_KEY` and the resolved `auth.json` path |
| `claude` | `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` | both variables |

On Linux / WSL the operator exports these variables. Nothing in the supervisor or reignlet sets them, and on a dispatched worker that holds a Codex subscription lease the harness scrubs `OPENAI_API_KEY`, `CODEX_API_KEY`, and `CODEX_ACCESS_TOKEN`, so that worker's credential is the auth file behind `CODEX_HOME`. A worker without that lease keeps the keys its dispatch gave it. SKILL.md Phase 4 "MR mode" gives the order in which `review-mr.sh` finds the GitLab token.

## Phase 2 steps

`SKILL.md` Phase 2 runs Steps 1 to 4 below, in order. The sections after
them, Step 0 to Step 3, give the one-time setup for each credential source.
`<SKILL_DIR>` is what `SKILL.md` Phase 2 says it is.

### Step 1: Detect credentials

Run the probe:

```bash
bash <SKILL_DIR>/scripts/detect-credentials.sh
```


Add `--all` when the run has a `REVIEW_PROVIDER_OVERRIDE`. The script reads no secret value and prints one line per fact:

| Line | Meaning |
|---|---|
| `codex_auth_file=<path>` | `${CODEX_HOME:-$HOME/.codex}/auth.json`, the file the Codex CLI reads |
| `codex_auth_file_present=yes\|no` | the file or a symlink to it exists |
| `keychain_probe=skipped` | the auth file exists and `--all` is absent, so no line below follows |
| `keychain=present\|absent` | macOS with the `security` command, or not |
| `codex_api_key_env=yes\|no` | `CODEX_API_KEY` or `CODEX_ACCESS_TOKEN` is set |
| `openai_api_key_env=yes\|no` | `OPENAI_API_KEY` is set, which alone does not resolve Codex |
| `openai_api_key_keychain=yes\|no\|absent` | Keychain entry `openai-api-key` exists |
| `claude_oauth_keychain=yes\|no\|absent` | Keychain entry `claude-oauth-token` exists |
| `claude_oauth_env=yes\|no` | `CLAUDE_CODE_OAUTH_TOKEN` is set |
| `anthropic_api_key_keychain=yes\|no\|absent` | Keychain entry `anthropic-api-key` exists |
| `anthropic_api_key_env=yes\|no` | `ANTHROPIC_API_KEY` is set |

The script runs on macOS and on Linux. On Linux, a worker Pod, or WSL, every Keychain line prints `absent`, and the auth file and the environment lines carry the resolution.

`CODEX_HOME` takes priority because supervisor-dispatched workers get a shared per-account home (`~/.reign/codex-homes/<label>/`) instead of `~/.codex`, and the harness scrubs the credential env vars from any worker that holds that lease. The auth file behind `CODEX_HOME` is then the only credential source.

With the auth file present and no override, resolution is complete (provider=codex). The script skips the Keychain probe in that case, because a probe of several Keychain services can trip the auto-mode classifier. Run the script in its own Bash call: a classifier denial cancels every other call in the same batch.

### Step 2 — Resolve `REVIEW_PROVIDER` and the Phase 4 template tokens

**If Phase 1 set `REVIEW_PROVIDER_OVERRIDE`**, skip the priority table. Pick the first credential from the Step 1 output that matches that provider (e.g., override=`claude` -> try `claude_oauth_*` first, then `anthropic_api_key_*`). If no matching credential is present, render the bootstrap message (Step 4) pointed at the chosen side only. Do not fall through to the other provider, because the user chose this provider on purpose.

**If no override**, walk the priority table top-to-bottom against the Step 1 output and stop at the first `yes`.

Either path produces three selection tokens the Phase 4 templates reference literally. They are not shell variables. Substitute them into the next Bash call before you run it.

- **`REVIEW_PROVIDER`** is `codex` or `claude`. Announce it as the provider rule at the end of `SKILL.md` Phase 2 says.
- **`REVIEW_AUTH_ENV_PREAMBLE`** is what to inline *before* the review command to put the credential in its environment. One of:
  - (empty) for Codex auth.json and exported env credentials, which need no preamble.
  - `CODEX_API_KEY=$(security find-generic-password -a "ai-review" -s "openai-api-key" -w) \`   (only on macOS Keychain source)
  - `CLAUDE_CODE_OAUTH_TOKEN=$(security find-generic-password -a "ai-review" -s "claude-oauth-token" -w) \`   (only on macOS Keychain source)
  - `ANTHROPIC_API_KEY=$(security find-generic-password -a "ai-review" -s "anthropic-api-key" -w) \`   (only on macOS Keychain source)
- **`REVIEW_PROVIDER_ENV`** is the provider choice the review command receives in its environment. The scripts resolve the provider themselves through `scripts/ai-review-provider.sh`, from the same credentials in the same order as the table, so most runs need nothing here. Exactly one of:
  - (empty) when Phase 1 set no override. On a supervisor worker the scripts follow the worker's agent; on a laptop they follow the credential this step found.
  - `AI_REVIEW_PROVIDER=<override> \` when Phase 1 set `REVIEW_PROVIDER_OVERRIDE`. The scripts then run that provider at the `ai-review` default model. Add `AI_REVIEW_MODEL=<model>` only when the user named a model.

### Step 3 — GitLab token (MR mode only)

A GitHub pull request skips this step. It reaches GitHub only through the
Gateway route with the run credential, and `scripts/review-pr.sh` checks both.

Run the check in its own Bash call, for the classifier reason Step 1 gives:

```bash
bash <SKILL_DIR>/scripts/check-gitlab-token.sh
```

The order is the one `scripts/review-mr.sh` uses, with the Keychain entry added last for a hand-run review. The script never prints the token. It prints:

| Line | Meaning |
|---|---|
| `gitlab_api_host=<host>\|unresolved` | `GITLAB_API_HOST`, or the first host `scripts/resolve-gitlab-api-host.sh` prints |
| `glab=present\|absent` | `glab` is on `PATH` |
| `worker_token_mount=present\|absent` | `REIGN_WORKER_GITLAB_TOKEN_FILE` names a readable file |
| `keychain=present\|absent` | macOS with the `security` command. Linux always prints `absent` |
| `gitlab_token_source=env` | `GITLAB_AI_REVIEW_TOKEN` is set |
| `gitlab_token_source=mount` | the file `REIGN_WORKER_GITLAB_TOKEN_FILE` names holds a token (worker Pods) |
| `gitlab_token_source=glab` | the `glab` login for the host holds a token |
| `gitlab_token_source=keychain` | Keychain entry `gitlab-token` exists. `review-mr.sh` reads it only through the preamble below |
| `gitlab_token_source=missing` | none of the above |
| `gitlab_token_valid=yes\|no\|skipped` | the token reads `projects/<group%2Fproject>` of `origin` on the host. `skipped` means no token, no host, or no `glab` |

If the source is `missing`, present AskUserQuestion with "Fix it for me / I'll do it myself / Abort" as Step 2 of the one-time setup below documents. The Codex/Claude choice above is independent of this step.

On `gitlab_token_valid=no`, stop and treat it as `missing`. An expired token, or a token for the wrong host, otherwise answers 401 only when the review posts its findings, at the end of a run that costs tens of minutes. The script passes the token to `glab` through the environment of one call, so no credential lands in argv.

Step 3 also produces **`REVIEW_GITLAB_ENV_PREAMBLE`**, the argv preamble that makes the token visible to `ai-review` in the same shell invocation. `scripts/review-mr.sh` resolves the env, mount, and glab sources itself, so MR mode needs this preamble only for a Keychain token or when you run `ai-review review-all` by hand:

- `env` or `mount`: empty. The shell exports the token, or `review-mr.sh` reads the mount. Only a worker has the mount, and a worker never runs the review by hand.
- `glab`: `GITLAB_AI_REVIEW_TOKEN="$(glab config get token --host "${GITLAB_API_HOST}")" \`
- `keychain`: `GITLAB_AI_REVIEW_TOKEN=$(security find-generic-password -a "ai-review" -s "gitlab-token" -w) \`

Keep the `glab` bridge local to the review command. Do not persist it to shell profile files. Do not print it.

### Step 4 — First-run bootstrap (all four priorities failed)

```
No AI-review credentials found. Pick one:

  Codex (recommended — matches the backend default)
    ChatGPT subscription:  codex login                       # populates ~/.codex/auth.json
    Or API key (macOS):    security add-generic-password -a ai-review -s openai-api-key -w '<your-key>'
    Or API key (Linux):    export CODEX_API_KEY=<your-key>   # add to ~/.envrc, OPENAI_API_KEY alone is refused

  Claude (fallback — still fully supported)
    OAuth (macOS):         claude setup-token; then security add-generic-password -a ai-review -s claude-oauth-token -w '<token>'
    Anthropic API key:     security add-generic-password -a ai-review -s anthropic-api-key -w '<your-key>'
                           or: export ANTHROPIC_API_KEY=<your-key>

See references/credential-setup.md for detailed setup and the single-line caveat
(Keychain entries with embedded newlines are read back as hex garbage).
```

Then `AskUserQuestion`: Done — re-check | Abort. On re-check, re-run Step 1.

**Env var persistence caveat.** Each Bash call gets a fresh shell, so a token you `export` in one call is gone in the next. Inline `REVIEW_AUTH_ENV_PREAMBLE` in the same Bash call as the review command (see Phase 4 examples).

## Step 0 — Pick a provider

The backend default is **Codex** — pick it unless you have a specific reason to use Claude:

- **Codex + ChatGPT subscription** (recommended): one-time `codex login`, no per-call billing.
- **Codex + OpenAI API key**: pay-per-token; simpler if you don't have a ChatGPT Pro/Plus subscription.
- **Claude OAuth**: if you already run Claude Code and have an OAuth token, or explicitly want Claude review prompts.
- **Claude + Anthropic API key**: pay-per-token; fallback if you don't want OAuth.

Skill Phase 2 walks this list top-to-bottom and stops at the first source it finds. You only need to set up one.

## Step 1a — Codex auth

### Subscription (auth.json)

```bash
codex login
```

This runs the Codex CLI's OAuth flow and writes `~/.codex/auth.json` (or `$CODEX_HOME/auth.json` when `CODEX_HOME` is set, as it is for supervisor-dispatched workers). It needs no Keychain entry and no flag. The Codex CLI that `ai-review` runs reads the file itself, and a symlink counts.

Verify with the probe SKILL.md Phase 2 Step 1 runs. It prints `codex_auth_file_present=yes` when the file is in place:

```bash
bash .agents/skills/review-ai/scripts/detect-credentials.sh
```

### API key (macOS)

```bash
security add-generic-password -a "ai-review" -s "openai-api-key" -w '<your-key>'
```

The skill exports this entry as `CODEX_API_KEY` for the review command (SKILL.md Phase 2 Step 2). **Use single quotes** and paste the key on a SINGLE LINE. If the stored value prints back as hex characters, there was a newline in the input. Delete and re-add it:

```bash
security delete-generic-password -a "ai-review" -s "openai-api-key"
security add-generic-password -a "ai-review" -s "openai-api-key" -w '<key-on-one-line>'
```

Verify:

```bash
security find-generic-password -a "ai-review" -s "openai-api-key" -w
```

### API key (Linux / WSL)

```bash
export CODEX_API_KEY='<your-key>'
# Add to ~/.envrc or ~/.zshrc for persistence across shells.
```

Export the key as `CODEX_API_KEY`. `codex exec` ignores `OPENAI_API_KEY`, and `ai-review` refuses a run whose only Codex credential is `OPENAI_API_KEY`.

## Step 1b — Claude OAuth (alternative)

The Claude OAuth token can't be extracted headlessly — it needs an interactive terminal.

**Step 1 — Generate the token:**

```bash
claude setup-token
```

**Step 2 — Store it (macOS):**

```bash
security add-generic-password -a "ai-review" -s "claude-oauth-token" -w '<paste-token-here>'
```

Same single-line caveat as above — if the Keychain prints hex, delete and re-add on one line.

**Verify:**

```bash
security find-generic-password -a "ai-review" -s "claude-oauth-token" -w
```

This should print the `sk-ant-...` token.

**Linux / WSL equivalent:**

```bash
export CLAUDE_CODE_OAUTH_TOKEN='<your-token>'
```

### Anthropic API key fallback

If you prefer an API key over OAuth:

```bash
# macOS
security add-generic-password -a "ai-review" -s "anthropic-api-key" -w '<your-key>'

# Linux / WSL
export ANTHROPIC_API_KEY='<your-key>'
```

## Step 2 — GitLab token (MR mode only)

Required only when the target is a GitLab MR (not for current-branch or named-branch mode). The preferred local setup is an authenticated `glab` session:

```bash
glab auth status --hostname '<your-gitlab-host>' -t
```

The review workflow asks `glab` for the token it would use itself:

```bash
glab config get token --host "$GITLAB_API_HOST"
```

This reads the effective token, so it works whether `glab` holds it in its
config file or takes it from `GITLAB_TOKEN` in the environment. Do not scrape
`glab auth status`: that prints prose, and a wording change turns the
extraction into an empty string that fails as a 401 an hour into a run.

Do not paste or commit the printed value. The skill captures it directly into
`GITLAB_AI_REVIEW_TOKEN` for the single review run. The `--hostname` flag
must match the MR's GitLab host so multi-host `glab` configs cannot return a
token for the wrong instance.

If `glab` itself is not configured, fix it with one of:

- Not installed: `brew install glab`
- Not authenticated: `glab auth login`
- Wrong host: `glab auth login --hostname <your-gitlab-host>`

If you need a persistent non-`glab` setup, use one of:

```bash
# Linux / WSL
export GITLAB_AI_REVIEW_TOKEN='<glpat-...>'

# macOS Keychain fallback
security add-generic-password -a "ai-review" -s "gitlab-token" -w '<glpat-...>' -U
```

## Step 3 — Verify

After setup, re-enter Phase 2 via the AskUserQuestion's "Done — re-check" option. Phase 2 re-runs Step 1 and prints the resolved `REVIEW_PROVIDER` before proceeding to Phase 3.

If you keep landing back on the bootstrap message, the stored value is probably mangled — inspect with `security find-generic-password ... -w` and re-add with single quotes on a single line (see the caveat in Step 1a / 1b).
