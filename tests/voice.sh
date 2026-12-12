#!/bin/sh
# Runs scripts/companion-voice against a stand-in office (tests/voice-office.py)
# with stand-in claude and codex programs (tests/fake-tool.py starts it as a
# session would). Needs sh, curl and Python 3, on macOS or Linux. Prints one
# line a check and exits 1 on a failure. Takes about 50 seconds.
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../scripts/companion-voice"
signal="$here/../scripts/agent-signal"
work=$(mktemp -d)
py=python3
trap 'kill "$office" 2>/dev/null; wait "$office" 2>/dev/null; pkill -f "fake-tool.py" 2>/dev/null; pkill -f "$work" 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/office" "$work/data" "$work/bin" "$work/fake" "$work/home/.watercooler"
$py "$here/voice-office.py" "$work/office" &
office=$!
i=0
while [ ! -s "$work/office/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
port=$(cat "$work/office/port")
log="$work/office/requests.jsonl"
key=cooler_agent_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA

cat > "$work/bin/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_OUT/claude-args"
pwd > "$FAKE_OUT/claude-cwd"
env > "$FAKE_OUT/claude-env"
cat > "$FAKE_OUT/claude-stdin"
# A failing run prints its error where the answer goes, as claude -p does.
[ -f "$FAKE_OUT/claude-fail" ] && { cat "$FAKE_OUT/claude-fail"; exit 1; }
[ -f "$FAKE_OUT/claude-sleep" ] && sleep "$(cat "$FAKE_OUT/claude-sleep")"
printf '{"say":"Beep!"}\n'
EOF
cat > "$work/bin/codex" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_OUT/codex-args"
env > "$FAKE_OUT/codex-env"
out=""
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
cat > "$FAKE_OUT/codex-stdin"
printf 'Boop!\n' > "$out"
EOF
chmod +x "$work/bin/claude" "$work/bin/codex"
export PATH="$work/bin:$PATH" FAKE_OUT="$work/fake"
printf '0.5' > "$work/office/hold"

failed=0
pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; failed=1; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
count() { n=$(grep -c "\"method\": \"$1\"" "$log" 2>/dev/null); echo "${n:-0}"; }
# Waits until there are $2 requests of method $1, or 6 seconds.
await() { i=0; while [ "$(count "$1")" -lt "$2" ] && [ $i -lt 60 ]; do sleep 0.1; i=$((i + 1)); done; }
# A voice is reparented to init; what it runs in the background shows the same
# command line under it, so only the voice itself is counted.
voices() { ps -ax -o ppid=,command= | grep -c "^ *1 sh .*[c]ompanion-voice run $1"; }
# Waits until no voice for $1 runs, or $2 tenths of a second.
gone() { i=0; while [ "$(voices "$1")" -gt 0 ] && [ $i -lt "$2" ]; do sleep 0.1; i=$((i + 1)); done; [ "$(voices "$1")" = 0 ]; }
last() { grep "\"method\": \"$1\"" "$log" | tail -n 1 | $py -c "import json,sys; print(json.load(sys.stdin)[\"$2\"] or '')"; }

# A session of the tool: <ctl> <tool> <mode> [times]
session() {
  rm -rf "$1"; mkdir -p "$1"
  $py "$here/fake-tool.py" "$script" "$2" "$3" "$1" "${4:-1}" </dev/null >/dev/null 2>&1 &
  i=0; while [ ! -s "$1/pid" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  cat "$1/pid"
}
plugin_env() {
  export CLAUDE_PLUGIN_DATA="$work/data" CLAUDE_PLUGIN_OPTION_KEY="$key" \
    CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port"
}

# ------------------------------------------------- the plugin, Claude Code
plugin_env
# What Claude Code gives its hooks about the open session.
a=$(export CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=s1 CLAUDE_CODE_CHILD_SESSION=1 \
  CLAUDE_CODE_MESSAGING_SOCKET=/tmp/sock CLAUDE_CODE_MESSAGING_TOKEN=t1 \
  CLAUDE_PID=1 CLAUDE_CONFIG_DIR="$work/config"; session "$work/a" claude plugin 2)
await GET 1
check "a session start starts a voice that asks the office" '[ "$(count GET)" -ge 1 ]'
check "with the key as a bearer token" '[ "$(last GET authorization)" = "Bearer $key" ]'
check "at /api/agent/companion" '[ "$(last GET path)" = /api/agent/companion ]'
check "one voice for a session, though it started twice" '[ "$(voices "claude plugin $a")" = 1 ]'
ps -ax -o command= > "$work/ps"
check "and nothing in the process list shows its key" '! grep -q "$key" "$work/ps"'

printf 'Write one line.\nAs JSON: {"say": "..."}' > "$work/office/queue/1"
await POST 1
id=$(head -n 1 "$work/office/handed")
check "the line is written and sent back with its id" '[ "$(last POST body)" = "$(printf "%s\n{\"say\":\"Beep!\"}" "$id")" ]'
check "as text/plain" '[ "$(last POST content_type)" = text/plain ]'
check "the tool is given exactly what the office asked" '[ "$(cat "$work/fake/claude-stdin")" = "$(printf "Write one line.\nAs JSON: {\"say\": \"...\"}")" ]'
args=$(tr '\n' ' ' < "$work/fake/claude-args")
check "claude -p with Haiku" 'case "$args" in "-p --model haiku "*) true ;; *) false ;; esac'
check "with no tools" 'grep -qx -- "--tools" "$work/fake/claude-args" && [ "$(sed -n "/^--tools$/{n;p;}" "$work/fake/claude-args")" = "" ]'
check "nothing kept, no project settings, no MCP, no hooks, no thinking" 'case "$args" in *"--no-session-persistence --setting-sources local --strict-mcp-config --settings {\"disableAllHooks\":true,\"alwaysThinkingEnabled\":false}"*) true ;; *) false ;; esac'
check "and no thinking by its variable either" 'grep -qx "MAX_THINKING_TOKENS=0" "$work/fake/claude-env"'
check "in an empty folder" '[ -z "$(ls -A "$(cat "$work/fake/claude-cwd")")" ]'
check "marked as the voice's own run" 'grep -qx "WATERCOOLER_VOICE=1" "$work/fake/claude-env"'
check "without the key in its environment" '! grep -q "$key" "$work/fake/claude-env"'
check "and not inside Claude Code" '! grep -q "^CLAUDECODE=" "$work/fake/claude-env"'
check "nor part of the open session" '! grep -q -E "^(CLAUDE_CODE_SESSION_ID|CLAUDE_CODE_CHILD_SESSION|CLAUDE_CODE_MESSAGING_SOCKET|CLAUDE_CODE_MESSAGING_TOKEN|CLAUDE_PID)=" "$work/fake/claude-env"'
check "but with the person's own Claude Code settings" 'grep -qx "CLAUDE_CONFIG_DIR=$work/config" "$work/fake/claude-env"'

printf '{"say":"x"}' > "$work/office/queue/2"
await POST 2
check "it goes on collecting" '[ "$(count POST)" = 2 ]'

printf 'stop' > "$work/a/end"
check "the end of the session stops it at once" 'gone "claude plugin $a" 20'
check "and leaves no request open" '! ps -ax -o command= | grep -q "[c]url.*127.0.0.1:$port"'
check "and no files" '[ -z "$(ls -A "$work/data/voice" 2>/dev/null)" ]'
n=$(count GET); sleep 1.2
check "and asks nothing more" '[ "$(count GET)" = "$n" ]'

# ------------------------------------------------- a tool closed, no hook
b=$(session "$work/b" claude plugin)
await GET $((n + 1))
printf 'exit' > "$work/b/end"
check "a voice ends soon after its tool is closed" 'gone "claude plugin $b" 30'

# ------------------------------------------------- what the office answers
n=$(count GET)
printf '421\n421\n' > "$work/office/get-answers"
c=$(session "$work/c" claude plugin)
await GET $((n + 2))
check "after a 421 it asks again at once, with the cell cookie" 'last GET cookie | grep -q "watercooler_cell=2"'
sleep 2
check "but after a second 421 in a row it waits before asking again" '[ "$(count GET)" = "$((n + 2))" ]'
printf 'stop' > "$work/c/end"
check "and a voice that is waiting still ends with its session" 'gone "claude plugin $c" 20'
printf '401\n' > "$work/office/get-answers"
c=$(session "$work/c2" claude plugin)
check "after a 401 it stops" 'gone "claude plugin $c" 30'
printf 'exit' > "$work/c2/end"

printf '404\n' > "$work/office/get-answers"
d=$(session "$work/d" claude plugin)
check "after a 404 it stops" 'gone "claude plugin $d" 30'
printf 'exit' > "$work/d/end"

# ------------------------------------------------- a slow tool
printf '30' > "$work/fake/claude-sleep"
e=$(session "$work/e" claude plugin)
n=$(count POST)
printf 'Slow' > "$work/office/queue/3"
t0=$(date +%s)
while [ "$(count POST)" -le "$n" ] && [ $(($(date +%s) - t0)) -lt 25 ]; do sleep 0.2; done
took=$(($(date +%s) - t0))
check "a tool that takes too long is given up after 18 seconds, and an empty answer is sent (${took} s)" '[ "$took" -ge 17 ] && [ "$took" -le 20 ] && [ "$(last POST body)" = "$(tail -n 1 "$work/office/handed")" ]'
rm -f "$work/fake/claude-sleep"
printf 'stop' > "$work/e/end"
gone "claude plugin $e" 20 >/dev/null

# ------------------------------------------------- a failing tool
printf 'Invalid API key · Please run /login\n' > "$work/fake/claude-fail"
e=$(session "$work/e2" claude plugin)
n=$(count POST)
printf 'Fail' > "$work/office/queue/3b"
await POST $((n + 1))
check "a tool that fails says nothing: an empty answer is sent, not its error" '[ "$(last POST body)" = "$(tail -n 1 "$work/office/handed")" ]'
rm -f "$work/fake/claude-fail"
printf 'stop' > "$work/e2/end"
gone "claude plugin $e" 20 >/dev/null

# ------------------------------------------------- nothing to start
before=$(count GET)
f=$(WATERCOOLER_VOICE=1 session "$work/f" claude plugin)
sleep 1
check "the voice's own runs of the tool start no voice" '[ "$(voices "claude plugin $f")" = 0 ]'
printf 'exit' > "$work/f/end"
g=$(CLAUDE_PLUGIN_OPTION_KEY=not-a-key session "$work/g" claude plugin)
sleep 0.5
check "no voice without a key" '[ "$(voices "claude plugin $g")" = 0 ]'
printf 'exit' > "$work/g/end"
h=$(CLAUDE_PLUGIN_OPTION_OFFICE=http://office.example session "$work/h" claude plugin)
sleep 0.5
check "no voice to an office over plain http" '[ "$(voices "claude plugin $h")" = 0 ]'
printf 'exit' > "$work/h/end"
check "and none asked the office" '[ "$(count GET)" = "$before" ]'

# ------------------------------------------------- the setup text, Codex
unset CLAUDE_PLUGIN_DATA CLAUDE_PLUGIN_OPTION_KEY CLAUDE_PLUGIN_OPTION_OFFICE
export HOME="$work/home"
printf '%s\n' "$key" > "$HOME/.watercooler/agent-key"
printf '%s\n' "http://127.0.0.1:$port/api/agent/signal" > "$HOME/.watercooler/agent-url"
j=$(WATERCOOLER_VOICE_MODEL=gpt-test session "$work/j" codex text)
n=$(count POST)
printf 'Write one line.' > "$work/office/queue/4"
await POST $((n + 1))
id=$(tail -n 1 "$work/office/handed")
check "with the setup text, Codex writes the line from its last message" '[ "$(last POST body)" = "$(printf "%s\nBoop!" "$id")" ]'
cargs=$(tr '\n' ' ' < "$work/fake/codex-args")
check "codex exec, not the person's config.toml (their MCP servers), nothing kept, read-only, low effort, no subagents or web search" 'case "$cargs" in "exec --ignore-user-config --ephemeral --skip-git-repo-check -s read-only -c model_reasoning_effort=low -c agents.enabled=false -c web_search=disabled --color never "*) true ;; *) false ;; esac'
check "with its tools, apps, plugins and hooks off" '(for f in shell_tool unified_exec apps plugins hooks; do case "$cargs" in *"-c features.$f=false"*) ;; *) exit 1 ;; esac; done)'
check "with the model the person chose" 'case "$cargs" in *"-m gpt-test "*" -o "*" - ") true ;; *) false ;; esac'
check "given the request on its standard input" '[ "$(cat "$work/fake/codex-stdin")" = "Write one line." ]'
check "marked as the voice's own run" 'grep -qx "WATERCOOLER_VOICE=1" "$work/fake/codex-env"'
rm "$HOME/.watercooler/agent-key"
check "removing the key stops it" 'gone "codex text $j" 30'
printf 'exit' > "$work/j/end"

# ------------------------------------------------- the mark keeps quiet
rm -f "$log"
printf '{"session_id":"s"}' | WATERCOOLER_VOICE=1 CLAUDE_PLUGIN_DATA="$work/data" \
  CLAUDE_PLUGIN_OPTION_KEY="$key" CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port" \
  sh "$signal" working
sleep 0.6
check "the agent mark sends nothing for the voice's own runs" '[ ! -f "$log" ]'

exit "$failed"
