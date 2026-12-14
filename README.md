# Watercooler for Claude Code

Your coding agent, in the office. With this plugin, your avatar in
[Watercooler](https://watercooler.place/agents/) carries a mark while Claude Code
works, another when it is waiting for you, and a third when it is done.
Colleagues see at a glance that you are waiting on your agent, not deep in
thought, and you are told "Your agent needs you." the moment it asks a
question, even while you are talking at the coffee machine.

Run three agents at once and the office shows the one that matters most:
waiting, then working, then done.

If you have a companion in the office (**Settings**, **Companion**), the
plugin also gives it a voice while a Claude Code session is open: Claude Code
writes its lines and its answers to you, on your own subscription. The rest
of the time it says built-in lines, unless your company has Watercooler's
Azure model switched on.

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

## Your companion's voice

While a session is open, a small loop (`scripts/companion-voice`, or
`scripts/companion-voice.ps1` on Windows) asks your
office whether your companion has something to say. When it has, the office
sends what the line is for: your companion's name, the personality you gave
it, what it is doing and where, and, when you talk to it, your message and
your last few exchanges. Nothing anybody else wrote is ever in it. The loop
runs Claude Code once to write that one line, then sends the line back
(on Windows the same options, started from PowerShell):

```text
MAX_THINKING_TOKENS=0 claude -p --model haiku --tools "" --no-session-persistence --setting-sources local --strict-mcp-config --settings '{"disableAllHooks":true,"alwaysThinkingEnabled":false}'
```

That run has no tools, keeps nothing, runs no hooks, reads no project or
plugin settings and does not think first, in an empty folder of its own, and
gives up after 18 seconds. When it fails or gives up, your companion says a
built-in line, never the error. A line takes about two seconds. It does not touch your session or its conversation, and it is not
your agent working: the mark shows nothing for it. Set
`WATERCOOLER_VOICE_MODEL` to use another model.

The loop starts when a session starts and stops when it ends or when Claude
Code closes. While no session is open your companion says built-in lines, or,
in a company that has Watercooler's Azure model switched on, lines that model
writes.
Settings, Companion in Watercooler says whether your voice is connected. It
runs on macOS, Linux and Windows (with or without Git for Windows).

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
- Windows 10 or 11 with Windows PowerShell 5.1 (it ships) or PowerShell 7.
  Git for Windows is not needed: the scripts for Windows
  (`scripts/*.ps1`) use only what PowerShell has. With Git for Windows
  Claude Code runs the hooks in Git Bash; without it in PowerShell. The hook
  lines work in both, and in either only the scripts for Windows act.
  Seen in Claude Code 2.1.346 on Windows 11 with Git for Windows: the hook
  lines ran in Git Bash, started `powershell.exe` with the plugin's key, office
  address and hook input, and the script for Windows acted. Without Git for
  Windows it is tried only with `sh` taken off the `PATH`.

## How it works

Five command hooks (`hooks/hooks.json`) run `scripts/agent-signal` with a fixed
word, and two more start and stop `scripts/companion-voice`. Every hook line
names both the script for macOS and Linux (`sh`) and its twin for Windows
(`powershell.exe`, a `.ps1` of the same name): the one that does not belong to
the system does nothing, and a closing `exit 0` keeps the other's "not found"
from failing the hook. The script reads the session id from the hook's input, decides at once
whether the word is new, and sends it in the background with a 3-second limit,
so Claude Code never waits for the office and never shows an error. It sends
`POST /api/agent/signal` with `Authorization: Bearer <key>` and the body
`<word> <number>`. Everything it remembers between calls is in the plugin's
data folder, which Claude Code deletes on uninstall.

The voice holds `GET /api/agent/companion` open with the same key; the office
answers 204 when there is nothing to say, or a request id and what to write.
The voice answers with `POST /api/agent/companion`: the id, then the line.

`tests/run.sh` and `tests/voice.sh` try both scripts against stand-in offices
on macOS and Linux; `tests/signal.ps1` and `tests/voice.ps1` try the scripts
for Windows (`-HostExe pwsh` for PowerShell 7). `tests/hooks.sh` and
`tests/hooks.ps1` run the lines of `hooks/hooks.json` the way each shell
would, with and without Git Bash.

One cost on Linux under WSL: Windows' `powershell.exe` is reachable there, so
each hook line starts it, it finds no such file and does nothing, and the hook
takes a moment longer.

## License

MIT
