# Runs each command of hooks/hooks.json the way Claude Code's shells would on
# Windows, against a stand-in office (tests/recorder.py), and checks that every
# hook sends exactly one signal, prints nothing and exits 0:
#   - Git Bash, with powershell.exe on the PATH (a Windows PC with Git for Windows);
#   - Windows PowerShell 5.1 and PowerShell 7 with no `sh` on the PATH (a Windows
#     PC without Git for Windows).
# The same lines on macOS and Linux are tested by tests/hooks.sh. Needs Python 3.
# Prints one line a check and exits 1 on a failure.
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = (Resolve-Path (Join-Path $here '..')).Path
$hooks = Get-Content (Join-Path $root 'hooks\hooks.json') -Raw | ConvertFrom-Json

$py = $null
foreach ($candidate in @('python', 'python3')) {
  foreach ($found in @(Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue)) {
    & $found.Source -c 'import sys; sys.exit(sys.version_info[0] != 3)' 2>$null
    if ($LASTEXITCODE -eq 0) { $py = $found.Source; break }
  }
  if ($py) { break }
}
if (-not $py) { Write-Host 'FAIL  Python 3 is needed for the stand-in office'; exit 1 }
$gitBash = ''
foreach ($found in @(Get-Command git -All -CommandType Application -ErrorAction SilentlyContinue)) {
  $dir = Split-Path -Parent $found.Source
  while ($dir -and -not $gitBash) {
    if (Test-Path (Join-Path $dir 'bin\bash.exe')) { $gitBash = Join-Path $dir 'bin\bash.exe' }
    $up = Split-Path -Parent $dir
    if ($up -eq $dir) { break }
    $dir = $up
  }
  if ($gitBash) { break }
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('wc-hooks-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $work 'office') | Out-Null
$office = Join-Path $work 'office'
$rec = Start-Process -FilePath $py -ArgumentList ('"' + (Join-Path $here 'recorder.py') + '"'), ('"' + $office + '"') -PassThru -WindowStyle Hidden
$portFile = Join-Path $office 'port'
for ($i = 0; $i -lt 60 -and -not ((Test-Path $portFile) -and (Get-Item $portFile).Length -gt 0); $i++) { Start-Sleep -Milliseconds 100 }
$port = (Get-Content $portFile -TotalCount 1).Trim()
$log = Join-Path $office 'requests.jsonl'
$key = 'cooler_agent_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
$script:failed = $false
$script:serial = 0

function Pass([string]$what) { Write-Host "ok    $what" }
function Fail([string]$what) { Write-Host "FAIL  $what"; $script:failed = $true }
function Check([string]$what, [bool]$ok) { if ($ok) { Pass $what } else { Fail $what } }
function Count-Requests { if (-not (Test-Path $log)) { return 0 } return @(Get-Content $log | Where-Object { $_ }).Count }
function Last-Body { return ((Get-Content $log | Where-Object { $_ } | Select-Object -Last 1) | ConvertFrom-Json).body }
function Tag-Of([string]$session) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($session))
  return (-join ($b | ForEach-Object { $_.ToString('x2') })).Substring(0, 12)
}

# What Claude Code does with a hook's command: puts the plugin's folders where
# ${CLAUDE_PLUGIN_ROOT} and ${CLAUDE_PLUGIN_DATA} stand, and exports the
# plugin's options. Seen in Claude Code 2.1.341 on Windows: the folders have
# forward slashes (C:/Users/...) when the command runs in Git Bash and
# backslashes when it runs in PowerShell.
$script:forward = $false
function Expand([string]$command, [string]$data) {
  $r = $root; $d = $data
  if ($script:forward) { $r = $root.Replace('\', '/'); $d = $data.Replace('\', '/') }
  return $command.Replace('${CLAUDE_PLUGIN_ROOT}', $r).Replace('${CLAUDE_PLUGIN_DATA}', $d)
}

$signalHooks = @(
  @{ word = 'working'; command = $hooks.hooks.UserPromptSubmit[0].hooks[0].command },
  @{ word = 'waiting'; command = $hooks.hooks.Notification[0].hooks[0].command },
  @{ word = 'done'; command = $hooks.hooks.Stop[0].hooks[0].command },
  @{ word = 'gone'; command = $hooks.hooks.SessionEnd[0].hooks[0].command }
)
$voiceHooks = @(
  $hooks.hooks.SessionStart[0].hooks[0].command,
  $hooks.hooks.SessionEnd[0].hooks[1].command
)


# Starts one shell with the hook command the way Claude Code does: hook JSON on
# stdin, the plugin's options in the environment, stdout and stderr read.
function Invoke-Shell([string]$exe, [string[]]$argv, [string]$stdin, [string]$path, [hashtable]$vars) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.UseShellExecute = $false
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  $psi.Arguments = (($argv | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' ')
  $psi.EnvironmentVariables['PATH'] = $path
  foreach ($k in $vars.Keys) { $psi.EnvironmentVariables[$k] = $vars[$k] }
  $p = [System.Diagnostics.Process]::Start($psi)
  $p.StandardInput.Write($stdin)
  $p.StandardInput.Close()
  $out = $p.StandardOutput.ReadToEnd()
  $err = $p.StandardError.ReadToEnd()
  if (-not $p.WaitForExit(60000)) { $p.Kill() }
  return [pscustomobject]@{ Code = $p.ExitCode; Out = $out; Err = $err }
}

# One case: the shell and its arguments (the command goes last), and which
# folders are off its PATH.
function Run-Case([string]$name, [string]$exe, [string[]]$lead, [string[]]$withoutPath) {
  Write-Host "--- $name"
  $path = $env:PATH
  if ($withoutPath) {
    $path = (($env:PATH -split ';') | Where-Object { $e = $_; $e -and -not ($withoutPath | Where-Object { $e -like "*$_*" }) }) -join ';'
  }
  foreach ($h in $signalHooks) {
    $script:serial++
    $session = "sess$($script:serial)"
    $data = Join-Path $work "data$($script:serial)"
    $vars = @{
      CLAUDE_PLUGIN_DATA = $data; CLAUDE_PLUGIN_ROOT = $root
      CLAUDE_PLUGIN_OPTION_KEY = $key; CLAUDE_PLUGIN_OPTION_OFFICE = "http://127.0.0.1:$port"
    }
    $before = Count-Requests
    $json = '{"session_id":"' + $session + '","hook_event_name":"x"}'
    $r = Invoke-Shell $exe ($lead + @((Expand $h.command $data))) $json $path $vars
    for ($i = 0; $i -lt 80 -and (Count-Requests) -lt ($before + 1); $i++) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds 1200
    Check "$name`: $($h.word) is sent once, with the session's tag" ((Count-Requests) -eq ($before + 1) -and (Last-Body) -eq "$($h.word) $(Tag-Of $session)")
    Check "$name`: the $($h.word) hook exits 0 and prints nothing on stdout" ($r.Code -eq 0 -and -not $r.Out)
    if ($r.Err) { Write-Host "note  $name`: $($h.word) wrote to stderr: $(($r.Err -split '\r?\n')[0])" }
  }
  # The voice's start and stop with no key: nothing runs, nothing is printed.
  foreach ($command in $voiceHooks) {
    $data = Join-Path $work 'voicedata'
    $vars = @{ CLAUDE_PLUGIN_DATA = $data; CLAUDE_PLUGIN_ROOT = $root; CLAUDE_PLUGIN_OPTION_KEY = ''; CLAUDE_PLUGIN_OPTION_OFFICE = "http://127.0.0.1:$port" }
    $r = Invoke-Shell $exe ($lead + @((Expand $command $data))) '{"session_id":"v"}' $path $vars
    Check "$name`: a voice hook with no key exits 0 and prints nothing" ($r.Code -eq 0 -and -not $r.Out)
  }
}

try {
  if ($gitBash) {
    $script:forward = $true
    Run-Case 'Git Bash' $gitBash @('-c') @()
    $script:forward = $false
  } else {
    Write-Host 'skip  Git Bash is not installed here'
  }
  $ps51 = (Get-Command powershell.exe -CommandType Application).Source
  Run-Case 'PowerShell 5.1, no sh' $ps51 @('-NoProfile', '-Command') @('\Git\')
  $pwsh = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($pwsh) {
    Run-Case 'PowerShell 7, no sh' $pwsh.Source @('-NoProfile', '-Command') @('\Git\')
  } else {
    Write-Host 'skip  PowerShell 7 is not installed here'
  }
} finally {
  if ($rec -and -not $rec.HasExited) { Stop-Process -Id $rec.Id -Force }
  Start-Sleep -Milliseconds 300
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
if ($script:failed) { exit 1 }
exit 0
