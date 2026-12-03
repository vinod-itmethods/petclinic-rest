# Agent Branch Merge and Cleanup

This file is referenced from step 10 of the land workflow. Only follow these
instructions when there are agent branches to merge or `.forge/agents/.active-id` exists.

## Merge completed agent branches

Check for completed agent branches that need merging:
```bash
forge agent status
```

If any agents are in `done` state with unmerged branches, merge them:
```bash
forge agent merge <task-id>
```

Repeat for each done agent. If merge conflicts arise, resolve them before continuing.

## Agent identity cleanup

If `.forge/agents/.active-id` exists, transition the agent to `done` and remove
its tracking files:
```bash
forge agent transition --state done --reason "Completed assigned work" --if-not-terminal 2>/dev/null
forge agent unregister 2>/dev/null
```

`forge agent transition` and `unregister` both default the agent ID to the value
in `.forge/agents/.active-id`; `unregister` removes the active-id sidecar.
