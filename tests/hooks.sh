#!/bin/sh
# Runs each command of hooks/hooks.json the way Claude Code's shell does on
# macOS and Linux, against a stand-in office (tests/recorder.py): every hook
# sends exactly one signal with the session's tag, prints nothing and exits 0,
# although each line also names powershell.exe, which is not here. The same
# lines on Windows are tested by tests/hooks.ps1. Needs sh, curl and Python 3.
set -u
case "${OSTYPE:-}" in msys*|cygwin*|win32*)
  echo "skip  Windows runs the lines through tests/hooks.ps1"; exit 0 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
py=""
for candidate in python3 python; do
  if $candidate -c 'import sys; sys.exit(sys.version_info[0] != 3)' 2>/dev/null; then
    py=$candidate; break
  fi
done
[ -n "$py" ] || { echo "FAIL  Python 3 is needed for the stand-in office"; exit 1; }
trap 'kill "$rec" 2>/dev/null; wait "$rec" 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/office"
$py "$here/recorder.py" "$work/office" &
rec=$!
i=0
while [ ! -s "$work/office/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
port=$(cat "$work/office/port")
log="$work/office/requests.jsonl"
key=cooler_agent_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
failed=0
pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; failed=1; }
count() { [ -f "$log" ] && wc -l < "$log" | tr -d ' ' || echo 0; }
last_body() { tail -n 1 "$log" | $py -c 'import json,sys; print(json.load(sys.stdin)["body"])'; }
tag_of() { printf '%s' "$1" | cksum | sed 's/ .*//'; }
# The command of one hook: event, index of the matcher group, index of the hook.
command_of() {
  $py -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"][sys.argv[2]][int(sys.argv[3])]["hooks"][int(sys.argv[4])]
print(h["command"])' "$root/hooks/hooks.json" "$1" "$2" "$3"
}
# Claude Code puts the plugin's folders where the two variables stand.
expand() { printf '%s' "$1" | sed -e "s|\${CLAUDE_PLUGIN_ROOT}|$root|g" -e "s|\${CLAUDE_PLUGIN_DATA}|$2|g"; }

n=0
for spec in "UserPromptSubmit 0 0 working" "Notification 0 0 waiting" "Stop 0 0 done" "SessionEnd 0 0 gone"; do
  set -- $spec
  n=$((n + 1)); session="sess$n"; data="$work/data$n"
  cmd=$(expand "$(command_of "$1" "$2" "$3")" "$data")
  before=$(count)
  out=$(printf '{"session_id":"%s","hook_event_name":"x"}' "$session" | \
    CLAUDE_PLUGIN_DATA="$data" CLAUDE_PLUGIN_ROOT="$root" CLAUDE_PLUGIN_OPTION_KEY="$key" \
    CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port" sh -c "$cmd" 2>/dev/null)
  code=$?
  i=0; while [ "$(count)" -lt $((before + 1)) ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  sleep 1
  [ "$(count)" = $((before + 1)) ] && [ "$(last_body)" = "$4 $(tag_of "$session")" ] \
    && pass "$4 is sent once, with the session's tag" || fail "$4 is sent once, with the session's tag"
  [ "$code" = 0 ] && [ -z "$out" ] && pass "the $4 hook exits 0 and prints nothing" || fail "the $4 hook exits 0 and prints nothing ($code)"
done

# The voice's start and stop with no key: nothing runs, nothing is printed.
for spec in "SessionStart 0 0" "SessionEnd 0 1"; do
  set -- $spec
  data="$work/voicedata"
  cmd=$(expand "$(command_of "$1" "$2" "$3")" "$data")
  out=$(printf '{"session_id":"v"}' | CLAUDE_PLUGIN_DATA="$data" CLAUDE_PLUGIN_ROOT="$root" \
    CLAUDE_PLUGIN_OPTION_KEY="" CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port" sh -c "$cmd" 2>/dev/null)
  code=$?
  [ "$code" = 0 ] && [ -z "$out" ] && pass "a voice hook with no key exits 0 and prints nothing" || fail "a voice hook with no key exits 0 and prints nothing ($code)"
done
exit $failed
