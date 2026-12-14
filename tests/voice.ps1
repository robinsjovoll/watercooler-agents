# Runs scripts/companion-voice.ps1 against a stand-in office
# (tests/voice-office.py) with a stand-in claude.exe (tests/fake-claude.cs,
# compiled here with the .NET Framework's csc) and a stand-in Claude Code
# process (tests/fake-tool-ps.py). Needs Windows, Python 3 and the .NET
# Framework's csc. Prints one line a check and exits 1 on a failure. Takes
# about two minutes. Run it with each host:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/voice.ps1
#   pwsh -NoProfile -File tests/voice.ps1
param([string]$HostExe = '')
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script = (Resolve-Path (Join-Path $here '..\scripts\companion-voice.ps1')).Path
$signal = (Resolve-Path (Join-Path $here '..\scripts\agent-signal.ps1')).Path
if (-not $HostExe) { $HostExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' } }
$hostPath = (Get-Command $HostExe -CommandType Application | Select-Object -First 1).Source

$py = $null
foreach ($candidate in @('python', 'python3')) {
  foreach ($found in @(Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue)) {
    & $found.Source -c 'import sys; sys.exit(sys.version_info[0] != 3)' 2>$null
    if ($LASTEXITCODE -eq 0) { $py = $found.Source; break }
  }
  if ($py) { break }
}
if (-not $py) { Write-Host 'FAIL  Python 3 is needed for the stand-in office'; exit 1 }
$csc = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { Write-Host 'FAIL  the .NET Framework csc is needed for the stand-in claude.exe'; exit 1 }

$work = Join-Path ([IO.Path]::GetTempPath()) ('wc-voice-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
foreach ($d in @('office', 'data', 'bin', 'fake', 'config')) { New-Item -ItemType Directory -Force -Path (Join-Path $work $d) | Out-Null }
$office = Join-Path $work 'office'
$data = Join-Path $work 'data'
$fake = Join-Path $work 'fake'
& $csc -nologo "-out:$(Join-Path $work 'bin\claude.exe')" (Join-Path $here 'fake-claude.cs') | Out-Null
$rec = Start-Process -FilePath $py -ArgumentList ('"' + (Join-Path $here 'voice-office.py') + '"'), ('"' + $office + '"') -PassThru -WindowStyle Hidden
$portFile = Join-Path $office 'port'
for ($i = 0; $i -lt 60 -and -not ((Test-Path $portFile) -and (Get-Item $portFile).Length -gt 0); $i++) { Start-Sleep -Milliseconds 100 }
$port = (Get-Content $portFile -TotalCount 1).Trim()
$log = Join-Path $office 'requests.jsonl'
$key = 'cooler_agent_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
Set-Content -Path (Join-Path $office 'hold') -Value '0.5'
$script:failed = $false
$script:tools = @()

# What the stand-in tool and the voice both see.
$env:PATH = (Join-Path $work 'bin') + ';' + $env:PATH
$env:FAKE_OUT = $fake
$env:CLAUDE_PLUGIN_OPTION_KEY = $key
$env:CLAUDE_PLUGIN_OPTION_OFFICE = "http://127.0.0.1:$port"
Remove-Item Env:WATERCOOLER_VOICE -ErrorAction SilentlyContinue

function Pass([string]$what) { Write-Host "ok    $what" }
function Fail([string]$what) { Write-Host "FAIL  $what"; $script:failed = $true }
function Check([string]$what, [bool]$ok) { if ($ok) { Pass $what } else { Fail $what } }

function Get-Requests {
  if (-not (Test-Path $log)) { return ,@() }
  return ,@(Get-Content $log | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}
function Count-Method([string]$method) { return @(@(Get-Requests)[0] | Where-Object { $_.method -eq $method }).Count }
function Last-Of([string]$method) { $r = @(@(Get-Requests)[0] | Where-Object { $_.method -eq $method }); if ($r.Count) { return $r[$r.Count - 1] } return $null }
function Await-Method([string]$method, [int]$n, [int]$tenths = 120) {
  for ($i = 0; $i -lt $tenths -and (Count-Method $method) -lt $n; $i++) { Start-Sleep -Milliseconds 100 }
}
function Handed-Last { return (Get-Content (Join-Path $office 'handed') | Select-Object -Last 1) }
# What was posted, without the line end the tool's own answer ends in.
function Posted-Body { return ([string](Last-Of 'POST').body).TrimEnd("`r", "`n") }

# The voice processes of one session.
function Get-Voices([string]$session) {
  $tag = Get-SessionTag $session
  return @(Get-CimInstance Win32_Process | Where-Object {
      $_.CommandLine -and $_.CommandLine.Contains('companion-voice.ps1') -and $_.CommandLine.Contains(' run claude plugin') -and $_.CommandLine.Contains("-Name $tag")
    })
}
function Get-VoiceCount([string]$session) { return @(Get-Voices $session).Count }
function Get-SessionTag([string]$session) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($session))
  return (-join ($b | ForEach-Object { $_.ToString('x2') })).Substring(0, 12)
}
function Wait-NoVoice([string]$session, [int]$tenths) {
  for ($i = 0; $i -lt $tenths -and (Get-VoiceCount $session) -gt 0; $i++) { Start-Sleep -Milliseconds 100 }
  return ((Get-VoiceCount $session) -eq 0)
}

# A session of the tool: starts the stand-in tool, which runs the start hook.
function Start-Session([string]$session, [int]$times = 1) {
  $ctl = Join-Path $work ("ctl-$session")
  Remove-Item -Recurse -Force $ctl -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force -Path $ctl | Out-Null
  $p = Start-Process -FilePath $py -PassThru -WindowStyle Hidden -ArgumentList ('"' + (Join-Path $here 'fake-tool-ps.py') + '"'), ('"' + $hostPath + '"'), ('"' + $script + '"'), ('"' + $data + '"'), ('"' + $ctl + '"'), "$times", $session
  $script:tools += $p
  for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $ctl 'pid')); $i++) { Start-Sleep -Milliseconds 100 }
  return $ctl
}
function End-Session([string]$ctl, [string]$how) { Set-Content -Path (Join-Path $ctl 'end') -Value $how }

try {
  Write-Host "host: $HostExe"
  # What Claude Code gives its hooks about the open session.
  $env:CLAUDECODE = '1'; $env:CLAUDE_CODE_SESSION_ID = 's1'; $env:CLAUDE_CODE_CHILD_SESSION = '1'
  $env:CLAUDE_CODE_MESSAGING_SOCKET = 'C:\tmp\sock'; $env:CLAUDE_CODE_MESSAGING_TOKEN = 't1'; $env:CLAUDE_PID = '1'
  $env:CLAUDE_CONFIG_DIR = Join-Path $work 'config'

  $a = Start-Session 'sa' 2
  Await-Method 'GET' 1 200
  Check 'a session start starts a voice that asks the office' ((Count-Method 'GET') -ge 1)
  $get = Last-Of 'GET'
  Check 'with the key as a bearer token' ($get.authorization -eq "Bearer $key")
  Check 'at /api/agent/companion' ($get.path -eq '/api/agent/companion')
  Check 'one voice for a session, though it started twice' ((Get-VoiceCount 'sa') -eq 1)
  $lines = (Get-CimInstance Win32_Process | ForEach-Object { $_.CommandLine }) -join "`n"
  Check 'and nothing in the process list shows its key' (-not $lines.Contains($key))

  Set-Content -Path (Join-Path $office 'queue\1') -NoNewline -Value "Write one line.`nAs JSON: {`"say`": `"...`"}"
  Await-Method 'POST' 1 200
  $id = Handed-Last
  $post = Last-Of 'POST'
  Check 'the line is written and sent back with its id' (([string]$post.body).TrimEnd("`r", "`n") -eq ("$id`n" + '{"say":"Beep!"}'))
  Check 'as text/plain' ($post.content_type -eq 'text/plain')
  Check 'the tool is given exactly what the office asked' ((Get-Content (Join-Path $fake 'claude-stdin') -Raw) -eq "Write one line.`nAs JSON: {`"say`": `"...`"}")
  $args2 = @(Get-Content (Join-Path $fake 'claude-args'))
  Check 'claude -p with Haiku' ($args2[0] -eq '-p' -and $args2[1] -eq '--model' -and $args2[2] -eq 'haiku')
  $toolsAt = [array]::IndexOf($args2, '--tools')
  Check 'with no tools' ($toolsAt -ge 0 -and ($args2.Count -gt $toolsAt + 1) -and $args2[$toolsAt + 1] -eq '--no-session-persistence' -eq $false -and $args2[$toolsAt + 1] -eq '')
  Check 'nothing kept, no project settings, no MCP' (($args2 -contains '--no-session-persistence') -and ($args2 -contains '--strict-mcp-config') -and $args2[[array]::IndexOf($args2, '--setting-sources') + 1] -eq 'local')
  $settingsPath = $args2[[array]::IndexOf($args2, '--settings') + 1]
  Check 'with no hooks and no thinking, from a settings file' ($settingsPath -like '*settings.json')
  $env2 = Get-Content (Join-Path $fake 'claude-env')
  Check 'and no thinking by its variable either' ($env2 -contains 'MAX_THINKING_TOKENS=0')
  Check 'in an empty folder' ((Get-Content (Join-Path $fake 'claude-cwd') -Raw).Trim().EndsWith('empty'))
  Check "marked as the voice's own run" ($env2 -contains 'WATERCOOLER_VOICE=1')
  Check 'without the key in its environment' (-not (($env2 -join "`n").Contains($key)))
  Check 'and not inside Claude Code' (-not ($env2 | Where-Object { $_ -like 'CLAUDECODE=*' }))
  Check 'nor part of the open session' (-not ($env2 | Where-Object { $_ -match '^(CLAUDE_CODE_SESSION_ID|CLAUDE_CODE_CHILD_SESSION|CLAUDE_CODE_MESSAGING_SOCKET|CLAUDE_CODE_MESSAGING_TOKEN|CLAUDE_PID)=' }))
  Check "but with the person's own Claude Code settings" ($env2 -contains ('CLAUDE_CONFIG_DIR=' + (Join-Path $work 'config')))

  Set-Content -Path (Join-Path $office 'queue\2') -NoNewline -Value '{"say":"x"}'
  Await-Method 'POST' 2 200
  Check 'it goes on collecting' ((Count-Method 'POST') -eq 2)

  End-Session $a 'stop'
  Check 'the end of the session stops it' (Wait-NoVoice 'sa' 100)
  $n = Count-Method 'GET'; Start-Sleep -Milliseconds 1500
  Check 'and asks nothing more' ((Count-Method 'GET') -eq $n)
  Check 'and leaves no files' (-not (Test-Path (Join-Path $data 'voice\*')))

  # ------------------------------------------------- a tool closed, no hook
  $b = Start-Session 'sb'
  Await-Method 'GET' ($n + 1) 200
  End-Session $b 'exit'
  Stop-Process -Id (Get-Content (Join-Path $b 'pid')) -Force -ErrorAction SilentlyContinue
  Check 'a voice ends soon after its tool is closed' (Wait-NoVoice 'sb' 600)

  # ------------------------------------------------- what the office answers
  $n = Count-Method 'GET'
  Set-Content -Path (Join-Path $office 'get-answers') -Value "421`n421"
  $c = Start-Session 'sc'
  Await-Method 'GET' ($n + 2) 200
  Check 'after a 421 it asks again at once, with the cell cookie' ((Last-Of 'GET').cookie -eq 'watercooler_cell=2')
  Start-Sleep -Seconds 2
  Check 'but after a second 421 in a row it waits before asking again' ((Count-Method 'GET') -eq ($n + 2))
  End-Session $c 'stop'
  Check 'and a voice that is waiting still ends with its session' (Wait-NoVoice 'sc' 100)

  Set-Content -Path (Join-Path $office 'get-answers') -Value '401'
  $c2 = Start-Session 'sc2'
  Check 'after a 401 it stops' (Wait-NoVoice 'sc2' 300)
  End-Session $c2 'exit'

  Set-Content -Path (Join-Path $office 'get-answers') -Value '404'
  $d = Start-Session 'sd'
  Check 'after a 404 it stops' (Wait-NoVoice 'sd' 300)
  End-Session $d 'exit'

  # ------------------------------------------------- a slow tool
  Set-Content -Path (Join-Path $fake 'claude-sleep') -Value '30'
  $e = Start-Session 'se'
  Await-Method 'GET' ((Count-Method 'GET') + 1) 200
  $n = Count-Method 'POST'
  Set-Content -Path (Join-Path $office 'queue\3') -NoNewline -Value 'Slow'
  $watch = [Diagnostics.Stopwatch]::StartNew()
  Await-Method 'POST' ($n + 1) 300
  $took = [math]::Round($watch.Elapsed.TotalSeconds)
  Check "a tool that takes too long is given up after 18 seconds, and an empty answer is sent ($took s)" ($took -ge 17 -and $took -le 22 -and (Posted-Body) -eq (Handed-Last))
  Remove-Item (Join-Path $fake 'claude-sleep') -Force
  End-Session $e 'stop'
  [void](Wait-NoVoice 'se' 100)
  Start-Sleep -Milliseconds 800
  Check 'and the slow tool is not left running' (-not (@(Get-Process -Name claude -ErrorAction SilentlyContinue) | Where-Object { $_.Path -and $_.Path.StartsWith($work) }))

  # ------------------------------------------------- a failing tool
  Set-Content -Path (Join-Path $fake 'claude-fail') -Value "Invalid API key - Please run /login"
  $e2 = Start-Session 'se2'
  Await-Method 'GET' ((Count-Method 'GET') + 1) 200
  $n = Count-Method 'POST'
  Set-Content -Path (Join-Path $office 'queue\3b') -NoNewline -Value 'Fail'
  Await-Method 'POST' ($n + 1) 200
  Check 'a tool that fails says nothing: an empty answer is sent, not its error' ((Posted-Body) -eq (Handed-Last))
  Remove-Item (Join-Path $fake 'claude-fail') -Force
  End-Session $e2 'stop'
  [void](Wait-NoVoice 'se2' 100)

  # ------------------------------------------------- nothing to start
  $before = Count-Method 'GET'
  $env:WATERCOOLER_VOICE = '1'
  $f = Start-Session 'sf'
  Start-Sleep -Seconds 1
  Check "the voice's own runs of the tool start no voice" ((Get-VoiceCount 'sf') -eq 0)
  End-Session $f 'exit'
  Remove-Item Env:WATERCOOLER_VOICE
  $env:CLAUDE_PLUGIN_OPTION_KEY = 'not-a-key'
  $g = Start-Session 'sg'
  Start-Sleep -Seconds 1
  Check 'no voice without a key' ((Get-VoiceCount 'sg') -eq 0)
  End-Session $g 'exit'
  $env:CLAUDE_PLUGIN_OPTION_KEY = $key
  $env:CLAUDE_PLUGIN_OPTION_OFFICE = 'http://office.example'
  $h = Start-Session 'sh'
  Start-Sleep -Seconds 1
  Check 'no voice to an office over plain http' ((Get-VoiceCount 'sh') -eq 0)
  End-Session $h 'exit'
  $env:CLAUDE_PLUGIN_OPTION_OFFICE = "http://127.0.0.1:$port"
  Check 'and none asked the office' ((Count-Method 'GET') -eq $before)

  # ------------------------------------------------- the mark keeps quiet
  Remove-Item $log -Force
  $env:WATERCOOLER_VOICE = '1'
  '{"session_id":"s"}' | & $HostExe -NoProfile -ExecutionPolicy Bypass -File $signal working (Join-Path $work 'markdata')
  Remove-Item Env:WATERCOOLER_VOICE
  Start-Sleep -Milliseconds 1500
  Check "the agent mark sends nothing for the voice's own runs" (-not (Test-Path $log))
} finally {
  foreach ($t in $script:tools) { if ($t -and -not $t.HasExited) { Stop-Process -Id $t.Id -Force -ErrorAction SilentlyContinue } }
  Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($work) -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  if ($rec -and -not $rec.HasExited) { Stop-Process -Id $rec.Id -Force }
  Start-Sleep -Milliseconds 500
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
if ($script:failed) { exit 1 }
exit 0
