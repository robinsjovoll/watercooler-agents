# Runs scripts/agent-signal.ps1 against a stand-in office (tests/recorder.py).
# Needs Windows PowerShell 5.1 or PowerShell 7 and Python 3 (python or py -3).
# Prints one line a check and exits 1 on a failure. Run it with each host:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/signal.ps1
#   pwsh -NoProfile -File tests/signal.ps1
param([string]$HostExe = '')
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script = Join-Path (Join-Path $here '..') 'scripts\agent-signal.ps1'
$script = (Resolve-Path $script).Path
if (-not $HostExe) {
  $HostExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
}

$py = $null
foreach ($candidate in @('python', 'python3')) {
  foreach ($found in @(Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue)) {
    & $found.Source -c 'import sys; sys.exit(sys.version_info[0] != 3)' 2>$null
    if ($LASTEXITCODE -eq 0) { $py = $found.Source; break }
  }
  if ($py) { break }
}
if (-not $py) { Write-Host 'FAIL  Python 3 is needed for the stand-in office'; exit 1 }

$work = Join-Path ([IO.Path]::GetTempPath()) ('wc-signal-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $work 'office'), (Join-Path $work 'data') | Out-Null
$office = Join-Path $work 'office'
$data = Join-Path $work 'data'
$rec = Start-Process -FilePath $py -ArgumentList ('"' + (Join-Path $here 'recorder.py') + '"'), ('"' + $office + '"') -PassThru -WindowStyle Hidden
$portFile = Join-Path $office 'port'
for ($i = 0; $i -lt 60 -and -not ((Test-Path $portFile) -and (Get-Item $portFile).Length -gt 0); $i++) { Start-Sleep -Milliseconds 100 }
$port = (Get-Content $portFile -TotalCount 1).Trim()
$log = Join-Path $office 'requests.jsonl'
$answers = Join-Path $office 'answers'
$key = 'cooler_agent_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
$script:failed = $false

function Pass([string]$what) { Write-Host "ok    $what" }
function Fail([string]$what) { Write-Host "FAIL  $what"; $script:failed = $true }
function Check([string]$what, [bool]$ok) { if ($ok) { Pass $what } else { Fail $what } }

function Get-Requests {
  if (-not (Test-Path $log)) { return @() }
  return ,@(Get-Content $log | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}
function Count-Requests { return @(Get-Requests)[0].Count }
function Await-Count([int]$n) {
  for ($i = 0; $i -lt 80 -and (Count-Requests) -lt $n; $i++) { Start-Sleep -Milliseconds 100 }
}
function Settle { Start-Sleep -Milliseconds 1500 }
function Last-Body { $r = @(Get-Requests)[0]; if ($r.Count) { return $r[$r.Count - 1].body } return '' }
function Tag-Of([string]$session) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($session))
  return (-join ($b | ForEach-Object { $_.ToString('x2') })).Substring(0, 12)
}

# One run of the hook, as Claude Code runs it: the hook's input on standard
# input, the plugin's options in the environment, the data folder as an argument.
function Hook([string]$word, [string]$session, $withKey = $key, $withOffice = "http://127.0.0.1:$port", [string]$dataDir = $data, [bool]$dataAsEnv = $false) {
  $json = '{"session_id":"' + $session + '","transcript_path":"C:\\tmp\\x","hook_event_name":"PostToolUse","tool_input":{"command":"echo SECRET-MARKER","session_id":"not-this-one"}}'
  $env:CLAUDE_PLUGIN_OPTION_KEY = $withKey
  $env:CLAUDE_PLUGIN_OPTION_OFFICE = $withOffice
  Remove-Item Env:CLAUDE_PLUGIN_DATA -ErrorAction SilentlyContinue
  $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, $word)
  if ($dataAsEnv) { $env:CLAUDE_PLUGIN_DATA = $dataDir } else { $argv += $dataDir }
  $out = $json | & $HostExe @argv 2>&1
  Remove-Item Env:CLAUDE_PLUGIN_DATA -ErrorAction SilentlyContinue
  return $out
}

try {
  Write-Host "host: $HostExe"

  [void](Hook 'working' 's1'); Await-Count 1
  Check "working is sent with the session's tag" ((Count-Requests) -eq 1 -and (Last-Body) -eq "working $(Tag-Of 's1')")
  $r = @(Get-Requests)[0][-1]
  Check 'the key is sent as a bearer token' ($r.authorization -eq "Bearer $key")
  Check 'to /api/agent/signal' ($r.path -eq '/api/agent/signal')
  Check 'as text/plain' ($r.content_type -eq 'text/plain')

  [void](Hook 'working' 's1'); Settle
  Check 'the same word again is not sent' ((Count-Requests) -eq 1)

  [void](Hook 'waiting' 's1'); [void](Hook 'working' 's1'); [void](Hook 'done' 's1'); Await-Count 2; Settle
  Check 'a finished turn ends on done' ((Last-Body) -eq "done $(Tag-Of 's1')")

  $all = (Get-Content $log -Raw)
  Check "nothing from the hook's input is sent" (-not $all.Contains('SECRET-MARKER'))
  Check "only the session id's checksum is sent" (-not $all.Contains('not-this-one'))

  $n = Count-Requests; [void](Hook 'working' 's2'); Await-Count ($n + 1)
  Check 'a second session has its own tag' ((Last-Body) -eq "working $(Tag-Of 's2')")

  $n = Count-Requests; [void](Hook 'gone' 's2'); Await-Count ($n + 1)
  $forgotten = Join-Path $data "state\$(Tag-Of 's2')"
  for ($i = 0; $i -lt 30 -and (Test-Path $forgotten); $i++) { Start-Sleep -Milliseconds 100 }
  Check 'gone is sent and the session forgotten' ((Last-Body) -eq "gone $(Tag-Of 's2')" -and -not (Test-Path $forgotten))

  Set-Content -Path $answers -Value '421'
  $n = Count-Requests; [void](Hook 'waiting' 's1'); Await-Count ($n + 2)
  $r = @(Get-Requests)[0][-1]
  Check 'a 421 is asked again with the cell cookie' ($r.cookie -eq 'watercooler_cell=2' -and $r.answered -eq 204)

  Set-Content -Path $answers -Value '401'
  $n = Count-Requests; [void](Hook 'working' 's1'); Await-Count ($n + 1); Settle
  $offFile = Join-Path $data 'off'
  Check 'a 401 stops sending, without keeping the key' ((Test-Path $offFile) -and -not ((Get-Content $offFile -Raw).Contains($key)))
  $n = Count-Requests; [void](Hook 'done' 's1'); Settle
  Check 'nothing is sent after a 401' ((Count-Requests) -eq $n)
  $other = 'cooler_agent_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB'
  $n = Count-Requests; [void](Hook 'waiting' 's1' $other); Await-Count ($n + 1)
  Check 'another key sends again' ((Count-Requests) -eq ($n + 1))

  Set-Content -Path $answers -Value '401'
  $n = Count-Requests; [void](Hook 'working' 's6' $other); Await-Count ($n + 1); Settle
  $third = 'cooler_agent_CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC'
  $n = Count-Requests; [void](Hook 'working' 's6' $third); Await-Count ($n + 1)
  Check 'after a 401, a new key sends the same word again' ((Count-Requests) -eq ($n + 1) -and (Last-Body) -eq "working $(Tag-Of 's6')")
  Settle
  Check 'a key the office takes again clears the refusal' (-not (Test-Path $offFile))

  $n = Count-Requests; [void](Hook 'working' 's3' ''); Settle
  Check 'no key: nothing sent, and status knows' ((Count-Requests) -eq $n -and (Get-Content (Join-Path $data 'last') -Raw).Contains('no-key'))
  [void](Hook 'working' 's3' 'not-a-key'); Settle
  Check 'a wrong key: nothing sent' ((Count-Requests) -eq $n -and (Get-Content (Join-Path $data 'last') -Raw).Contains('not-a-key'))
  [void](Hook 'working' 's3' $key 'http://example.com'); Settle
  Check 'plain http to another host: nothing sent' ((Count-Requests) -eq $n -and (Get-Content (Join-Path $data 'last') -Raw).Contains('not-https'))
  [void](Hook 'nonsense' 's3'); Settle
  Check 'an unknown word: nothing sent' ((Count-Requests) -eq $n)

  $out = Hook 'working' 's4' $third "http://127.0.0.1:$port/some/page?x=1"; Await-Count ($n + 1)
  Check 'an address with a path is reduced to its origin, and nothing is printed' ((Count-Requests) -eq ($n + 1) -and -not $out)

  $n = Count-Requests; [void](Hook 'waiting' 's7' " $key " "  http://127.0.0.1:$port#top "); Await-Count ($n + 1)
  Check 'spaces round the key and address are dropped, and a #fragment' ((Last-Body) -eq "waiting $(Tag-Of 's7')")
  $n = Count-Requests; [void](Hook 'working' 's7' $key "http://127.0.0.1:${port}?x=1"); Await-Count ($n + 1)
  Check 'an address with a ?query and no path is reduced to its origin' ((Count-Requests) -eq ($n + 1))

  # The data folder from CLAUDE_PLUGIN_DATA when no argument names it.
  $envData = Join-Path $work 'envdata'
  $n = Count-Requests; [void](Hook 'working' 's8' $key "http://127.0.0.1:$port" $envData $true); Await-Count ($n + 1)
  Check 'the data folder comes from CLAUDE_PLUGIN_DATA when no argument gives it' ((Test-Path (Join-Path $envData 'state')) -and (Count-Requests) -eq ($n + 1))

  # An unreachable office holds no hook: two runs, one of them gone, return
  # before the network is asked (the limit is the host's own start-up, twice).
  $watch = [Diagnostics.Stopwatch]::StartNew()
  [void](Hook 'waiting' 's5' $key 'https://10.255.255.1')
  [void](Hook 'gone' 's5' $key 'https://10.255.255.1')
  $ms = $watch.ElapsedMilliseconds
  Check "an unreachable office holds no hook ($ms ms for two)" ($ms -lt 4000)

  # The end of a session returns before the office answers.
  Set-Content -Path $answers -Value '204:2'
  $n = Count-Requests
  $watch = [Diagnostics.Stopwatch]::StartNew()
  [void](Hook 'gone' 's9')
  $ms = $watch.ElapsedMilliseconds
  Check "gone returns before a slow office answers ($ms ms, the office takes 2 s)" ($ms -lt 1500)
  Await-Count ($n + 1)
  Check 'and gone still reaches the office' ((Last-Body) -eq "gone $(Tag-Of 's9')")
} finally {
  if ($rec -and -not $rec.HasExited) { Stop-Process -Id $rec.Id -Force }
  Start-Sleep -Milliseconds 300
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
if ($script:failed) { exit 1 }
exit 0
