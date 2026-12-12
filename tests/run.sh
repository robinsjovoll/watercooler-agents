#!/bin/sh
# Runs scripts/agent-signal against a stand-in office (tests/recorder.py).
# Needs sh, curl and Python 3. Prints one line a check and exits 1 on a
# failure. SH names another shell to run the script with, as in SH=dash.
# Runs in Git Bash on Windows too.
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../scripts/agent-signal"
work=$(mktemp -d)
shell="${SH:-sh}"
# Python 3 under the name it has here (on Windows often python or py -3).
py=""
for candidate in python3 python "py -3"; do
  if $candidate -c 'import sys; sys.exit(sys.version_info[0] != 3)' 2>/dev/null; then
    py=$candidate; break
  fi
done
[ -n "$py" ] || { echo "FAIL  Python 3 is needed for the stand-in office"; exit 1; }
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) windows=1 ;; *) windows=0 ;; esac
trap 'kill "$rec" 2>/dev/null; wait "$rec" 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/office" "$work/data"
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
# Waits until the log has $1 lines, or 5 seconds.
await() { i=0; while [ "$(count)" -lt "$1" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
settle() { sleep 0.6; }
input() { printf '{"session_id":"%s","transcript_path":"/tmp/x","hook_event_name":"PostToolUse","tool_input":{"command":"echo SECRET-MARKER","session_id":"not-this-one"}}' "$1"; }
hook() { # word session [key] [office]
  input "$2" | CLAUDE_PLUGIN_DATA="$work/data" CLAUDE_PLUGIN_OPTION_KEY="${3-$key}" \
    CLAUDE_PLUGIN_OPTION_OFFICE="${4-http://127.0.0.1:$port}" $shell "$script" "$1"
}
last_body() { tail -n 1 "$log" | $py -c 'import json,sys; print(json.load(sys.stdin)["body"])'; }
tag_of() { printf '%s' "$1" | cksum | sed 's/ .*//'; }

hook working s1; await 1
[ "$(count)" = 1 ] && [ "$(last_body)" = "working $(tag_of s1)" ] && pass "working is sent with the session's tag" || fail "working is sent with the session's tag"
tail -n 1 "$log" | grep -q "\"authorization\": \"Bearer $key\"" && pass "the key is sent as a bearer token" || fail "the key is sent as a bearer token"
tail -n 1 "$log" | grep -q '"path": "/api/agent/signal"' && pass "to /api/agent/signal" || fail "to /api/agent/signal"
tail -n 1 "$log" | grep -q '"content_type": "text/plain"' && pass "as text/plain" || fail "as text/plain"

hook working s1; settle
[ "$(count)" = 1 ] && pass "the same word again is not sent" || fail "the same word again is not sent"

hook waiting s1; hook working s1; hook done s1; await 2; settle
[ "$(last_body)" = "done $(tag_of s1)" ] && pass "a finished turn ends on done" || fail "a finished turn ends on done ($(last_body))"

grep -q SECRET-MARKER "$log" && fail "nothing from the hook's input is sent" || pass "nothing from the hook's input is sent"
grep -q not-this-one "$log" && fail "only the session id's checksum is sent" || pass "only the session id's checksum is sent"

n=$(count); hook working s2; await $((n + 1))
[ "$(last_body)" = "working $(tag_of s2)" ] && pass "a second session has its own tag" || fail "a second session has its own tag"

n=$(count); hook gone s2; await $((n + 1))
[ "$(last_body)" = "gone $(tag_of s2)" ] && [ ! -f "$work/data/state/$(tag_of s2)" ] && pass "gone is sent and the session forgotten" || fail "gone is sent and the session forgotten"

printf '421\n' > "$work/office/answers"
n=$(count); hook waiting s1; await $((n + 2))
tail -n 1 "$log" | grep -q '"cookie": "watercooler_cell=2"' && tail -n 1 "$log" | grep -q '"answered": 204' && pass "a 421 is asked again with the cell cookie" || fail "a 421 is asked again with the cell cookie"

printf '401\n' > "$work/office/answers"
n=$(count); hook working s1; await $((n + 1)); settle
[ -f "$work/data/off" ] && ! grep -q "$key" "$work/data/off" && pass "a 401 stops sending, without keeping the key" || fail "a 401 stops sending, without keeping the key"
n=$(count); hook done s1; settle
[ "$(count)" = "$n" ] && pass "nothing is sent after a 401" || fail "nothing is sent after a 401"
other=cooler_agent_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
n=$(count); hook waiting s1 "$other"; await $((n + 1))
[ "$(count)" = $((n + 1)) ] && pass "another key sends again" || fail "another key sends again"

printf '401\n' > "$work/office/answers"
n=$(count); hook working s6 "$other"; await $((n + 1)); settle
third=cooler_agent_CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC
n=$(count); hook working s6 "$third"; await $((n + 1))
[ "$(count)" = $((n + 1)) ] && [ "$(last_body)" = "working $(tag_of s6)" ] && pass "after a 401, a new key sends the same word again" || fail "after a 401, a new key sends the same word again"
settle
[ ! -f "$work/data/off" ] && pass "a key the office takes again clears the refusal" || fail "a key the office takes again clears the refusal"

n=$(count); hook working s3 ""; settle
[ "$(count)" = "$n" ] && grep -q no-key "$work/data/last" && pass "no key: nothing sent, and status knows" || fail "no key: nothing sent, and status knows"
hook working s3 "not-a-key"; settle
[ "$(count)" = "$n" ] && grep -q not-a-key "$work/data/last" && pass "a wrong key: nothing sent" || fail "a wrong key: nothing sent"
hook working s3 "$key" "http://example.com"; settle
[ "$(count)" = "$n" ] && grep -q not-https "$work/data/last" && pass "plain http to another host: nothing sent" || fail "plain http to another host: nothing sent"
hook nonsense s3; settle
[ "$(count)" = "$n" ] && pass "an unknown word: nothing sent" || fail "an unknown word: nothing sent"

out=$(hook working s4 "$third" "http://127.0.0.1:$port/some/page?x=1" 2>&1); await $((n + 1))
[ -z "$out" ] && [ "$(count)" = $((n + 1)) ] && pass "an address with a path is reduced to its origin, and nothing is printed" || fail "an address with a path is reduced to its origin"

start=$($py -c 'import time; print(int(time.time()*1000))')
hook waiting s5 "$key" "https://10.255.255.1"
hook gone s5 "$key" "https://10.255.255.1"
end=$($py -c 'import time; print(int(time.time()*1000))')
# Two runs of the script, with no wait for the network (curl's limit is 3
# seconds). Git Bash starts programs slowly, so Windows is allowed more.
limit=300; [ "$windows" = 1 ] && limit=1500
[ $((end - start)) -lt "$limit" ] && pass "an unreachable office holds no hook ($((end - start)) ms for two)" || fail "an unreachable office holds a hook ($((end - start)) ms for two)"

if [ "$windows" = 1 ]; then
  echo "skip  the data folder is private (Git Bash does not keep Unix modes; the folder is in your profile)"
else
  ls -ld "$work/data" | grep -q '^drwx------' && pass "the data folder is private" || fail "the data folder is private"
fi

n=$(count); hook waiting s7 " $key
" "  http://127.0.0.1:$port#top "; await $((n + 1))
[ "$(last_body)" = "waiting $(tag_of s7)" ] && pass "spaces round the key and address are dropped, and a #fragment" || fail "spaces round the key and address are dropped, and a #fragment"
n=$(count); hook working s7 "$key" "http://127.0.0.1:$port?x=1"; await $((n + 1))
[ "$(count)" = $((n + 1)) ] && pass "an address with a ?query and no path is reduced to its origin" || fail "an address with a ?query and no path is reduced to its origin"

# Windows hands the data folder over as C:\Users\...: the script uses it
# with forward slashes.
mkdir -p "$work/win"
n=$(count)
input s8 | CLAUDE_PLUGIN_DATA="$work/win\\data" CLAUDE_PLUGIN_OPTION_KEY="$key" \
  CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port" $shell "$script" working
await $((n + 1))
[ -d "$work/win/data/state" ] && [ ! -e "$work/win\\data" ] && pass "a data folder with backslashes is used with forward slashes" || fail "a data folder with backslashes is used with forward slashes"

# Git Bash starts programs slowly and a plugin's end of session hooks have
# 1.5 seconds in all, so gone runs no more than dd, awk and cksum before it
# returns. The office answers late, so what the background does comes after.
mkdir -p "$work/shim"
for p in dd awk cksum tr sed mkdir chmod date rm cat find curl sleep; do
  real=$(command -v "$p") || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$p" "$work/ran" "$real" > "$work/shim/$p"
  chmod +x "$work/shim/$p"
done
printf '204:1\n' > "$work/office/answers"
: > "$work/ran"
mkdir -p "$work/data2/state"
input s9 | PATH="$work/shim:$PATH" CLAUDE_PLUGIN_DATA="$work/data2" CLAUDE_PLUGIN_OPTION_KEY="$key" \
  CLAUDE_PLUGIN_OPTION_OFFICE="http://127.0.0.1:$port" $shell "$script" gone
ran=$(grep -v '^curl$' "$work/ran" | sort | tr '\n' ' ')
[ "$ran" = "awk cksum dd " ] && pass "gone runs only dd, awk and cksum before it returns" || fail "gone runs only dd, awk and cksum before it returns ($ran)"
n=$(count); await $((n + 1)); sleep 1.2
grep -q '"body": "gone ' "$log" && tail -n 1 "$log" | grep -q "gone $(tag_of s9)" && pass "and gone still reaches the office" || fail "and gone still reaches the office"

exit $failed
