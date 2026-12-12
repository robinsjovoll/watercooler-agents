"""Stands in for Claude Code or Codex in tests/voice.sh: runs the voice's
start hook <times> times, as a session start would, then waits until
<ctl>/end appears. "stop" in it runs the end-of-session hook first; anything
else just exits, as a tool that was closed would."""
import os
import subprocess
import sys
import time

script, tool, mode, ctl, times = sys.argv[1:6]
extra = [mode] if mode == "plugin" else []
for _ in range(int(times)):
    subprocess.run(["sh", script, "start", tool] + extra, stdin=subprocess.DEVNULL)
with open(os.path.join(ctl, "pid"), "w") as f:
    f.write(str(os.getpid()))
end = os.path.join(ctl, "end")
while not os.path.exists(end):
    time.sleep(0.05)
with open(end) as f:
    how = f.read().strip()
if how == "stop":
    subprocess.run(["sh", script, "stop", tool] + extra, stdin=subprocess.DEVNULL)
