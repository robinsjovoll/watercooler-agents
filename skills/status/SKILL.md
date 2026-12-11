---
name: status
description: Says whether the Watercooler agent mark works in this Claude Code, what the office last answered, and what to do when it refused. Never shows the key.
disable-model-invocation: true
allowed-tools: Bash(sh *)
---

!`sh "${CLAUDE_PLUGIN_ROOT}/scripts/status" "${CLAUDE_PLUGIN_DATA}"`

Tell the person what the lines above say, in a sentence or two, keeping their meaning. Call it the agent mark: it is not a status. Do not run anything else and do not look for the agent key: Claude Code keeps it in its credential store, and it is not needed here.
