"""Stands in for Claude Code in tests/voice.ps1: runs the voice's start hook
<times> times, as a session start does (the hook's input on standard input),
then waits until <ctl>/end appears. "stop" in it runs the end-of-session hook
first; anything else just exits, as a tool that was closed would."""
import os
import subprocess
import sys
import time

host, script, data, ctl, times, session = sys.argv[1:7]
hook_input = '{"session_id":"%s","hook_event_name":"SessionStart"}' % session
base = [host, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]
for _ in range(int(times)):
    subprocess.run(base + ["start", "claude", "plugin", data],
                   input=hook_input.encode(), stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)
with open(os.path.join(ctl, "pid"), "w") as f:
    f.write(str(os.getpid()))
end = os.path.join(ctl, "end")
while not os.path.exists(end):
    time.sleep(0.05)
with open(end) as f:
    how = f.read().strip()
if how == "stop":
    subprocess.run(base + ["stop", "claude", "plugin", data],
                   input=hook_input.encode(), stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)
