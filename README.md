# Watercooler for Claude Code

Your coding agent, in the office. With this plugin, your avatar in
[Watercooler](https://watercooler.place/agents/) carries a mark while Claude Code
works, another when it is waiting for you, and a third when it is done.
Colleagues see at a glance that you are waiting on your agent, not deep in
thought, and you are told "Your agent needs you." the moment it asks a
question, even while you are talking at the coffee machine.

Run three agents at once and the office shows the one that matters most:
waiting, then working, then done.

## Install

1. In Watercooler, open **Settings**, **Coding agents** and make a key. If the
   tab says coding agents are not turned on, your company's administrator
   turns them on under **People**.
2. In Claude Code:

   ```text
   /plugin install watercooler --marketplace robinsjovoll/watercooler-agents
   ```

   Press `y` to add the marketplace and choose where to install.

3. Claude Code asks for the plugin's options. Paste the key as the **Agent
   key**, leave the **Office address** as it is unless your company runs
   Watercooler on its own address, and choose **Save configuration**. The
   mark follows your next prompt.

With a Claude Code older than 2.1.275, add the marketplace first:

```text
/plugin marketplace add robinsjovoll/watercooler-agents
/plugin install watercooler@watercooler-agents
```

From a terminal instead:

```bash
claude plugin marketplace add robinsjovoll/watercooler-agents
claude plugin install watercooler@watercooler-agents
```

Then run `/plugin configure watercooler@watercooler-agents` in Claude Code
and paste the key.

## What it sends

One word at a time, and a short number that tells two sessions apart:

| When                                      | Word      |
| ----------------------------------------- | --------- |
| You send a prompt                         | `working` |
| Claude Code asks permission or a question | `waiting` |
| A tool call finishes                      | `working` |
| Claude Code finishes its turn             | `done`    |
| The session ends                          | `gone`    |

The number is a checksum of Claude Code's session id; the id itself is never
sent. Your prompts, code, file names, commands and Claude's answers never leave
your computer through this plugin. A word is sent only when it changes, or
once every ten minutes while a long task runs.

The office keeps the word in memory and nowhere else. It is not a status: it
never sets you to Busy or Away. In Watercooler, under **Settings**, **Coding
agents**, you can keep the mark to yourself, and **Clear agent mark** on your
own card removes it.

## Your key

The key is a plugin option marked sensitive. Claude Code hides it once it is
entered and keeps it in its credential store, not in a settings file and not
in any project. It never passes through the conversation, so the model never
sees it, and the model's own shell commands do not get it. The hooks get it
from their environment and hand it to `curl` on standard input, so it is on no
command line either.

- Change it: `/plugin configure watercooler@watercooler-agents`
- Pause the mark: `/plugin disable watercooler@watercooler-agents`
- Remove everything: `/plugin uninstall watercooler@watercooler-agents`
  removes the key and the plugin's data folder too.

A key that the office refuses (deleted, or coding agents turned off) stops
the plugin sending until you set another.

## Is it working?

Run `/watercooler:status`. It says what the office last answered and what to
do about it, and never shows the key.

If you set Watercooler up earlier by pasting the setup text from Settings,
both send each word. Delete `~/.watercooler/agent-key` to keep only the
plugin.

## Requirements

- Claude Code with plugin options; tried with 2.1.286 and 2.1.345.
- macOS or Linux, with `sh` and `curl`, which both ship.
- Windows with [Git for Windows](https://git-scm.com/downloads/win): Claude
  Code runs the hooks in its Git Bash, which has `sh` and `curl`. Without Git
  for Windows Claude Code runs them in PowerShell, where they cannot start;
  use the setup text in Watercooler under **Settings**, **Coding agents**
  instead.

## How it works

Five command hooks (`hooks/hooks.json`) run `scripts/agent-signal` with a fixed
word. The script reads the session id from the hook's input, decides at once
whether the word is new, and sends it in the background with a 3-second limit,
so Claude Code never waits for the office and never shows an error. It sends
`POST /api/agent/signal` with `Authorization: Bearer <key>` and the body
`<word> <number>`. Everything it remembers between calls is in the plugin's
data folder, which Claude Code deletes on uninstall.

## License

MIT
