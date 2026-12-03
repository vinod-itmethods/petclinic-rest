# Validate a rebased branch

Follow [focused local validation](../../testing-design/SKILL.md#focused-local-validation).
Compare the rebased changes with the previous branch using `git range-diff`.
Select tests for conflict resolutions, changed upstream contracts, and direct callers.
Run the selected Nx checks before pushing. Do not append every affected test tier.

Install missing dependencies with `review-ai/scripts/ensure-node-modules.sh`.
Treat failed project queries as failures. An empty affected set does not
require a repository-wide fallback. Inspect the diff and select relevant checks.
Use `coder-ssh` before reporting missing private-module authentication.

Record commands, scope, results, and limitations. Missing infrastructure and
skipped tests are not passing evidence. Return failures to the main workflow
for repair. CI retains broader tests and coverage gates. Never lower thresholds
or use partial profiles to claim full coverage.
