# Watercooler: your companion's voice, for Claude Code on Windows without Git
# Bash. The same job as scripts/companion-voice, for Windows PowerShell 5.1 and
# PowerShell 7.
#
# While a Claude Code session is open, this collects from your office what your
# companion should say, has your own Claude Code write that one line with every
# tool of its own off, and sends the line back. That is all it sends; nothing
# about your work is read or sent. It never prints.
#
#   companion-voice.ps1 start claude plugin <data folder>   at the start of a session
#   companion-voice.ps1 stop  claude plugin <data folder>   at the end of a session
#
# It runs until Claude Code's process ends, the session ends, or 12 hours. Only
# Claude Code as the plugin: Codex and the pasted setup text are not on Windows.

param(
  [string]$Cmd = '',
  [string]$Tool = '',
  [string]$Mode = '',
  [string]$Data = '',
  [string]$Name = '',
  [int]$ToolPid = 0
)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

try {
  . (Join-Path $PSScriptRoot 'lib.ps1')
  if ($Tool -ne 'claude' -or $Mode -ne 'plugin') { exit 0 }
  if (@('start', 'stop', 'run') -notcontains $Cmd) { exit 0 }
  # The voice's own runs of the tool start no voice of their own.
  if ($env:WATERCOOLER_VOICE) { exit 0 }
  if (-not $Data) { $Data = $env:CLAUDE_PLUGIN_DATA }
  if (-not $Data) { exit 0 }
  $voice = Join-Path $Data 'voice'

  # The session's name here: the checksum of its id, as agent-signal.ps1 makes
  # it, from the hook's input.
  function Get-SessionName {
    $text = ''
    if ([Console]::IsInputRedirected) {
      $text = [Console]::In.ReadToEnd()
      if ($text.Length -gt 4096) { $text = $text.Substring(0, 4096) }
    }
    if ($text -match '"session_id"\s*:\s*"([^"]*)"') { return (Get-Hex $Matches[1] 12) }
    return ''
  }

  # The tool's own process: the first parent that is not a shell.
  function Get-ToolPid {
    $shells = @('powershell', 'pwsh', 'cmd', 'sh', 'bash', 'env', 'nohup', 'conhost', 'openconsole', 'wsl')
    $id = $PID
    for ($n = 0; $n -lt 8; $n++) {
      $me = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$id"
      if (-not $me) { return 0 }
      $parent = [int]$me.ParentProcessId
      $up = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$parent"
      if (-not $up) { return 0 }
      $base = [IO.Path]::GetFileNameWithoutExtension([string]$up.Name).ToLowerInvariant()
      if ($shells -notcontains $base) { return $parent }
      $id = $parent
    }
    return 0
  }

  # Stops a process and what it started.
  function Stop-Tree([int]$id) {
    if ($id -le 0) { return }
    & taskkill.exe /PID $id /T /F 2>&1 | Out-Null
  }

  function Test-Alive([int]$id) {
    if ($id -le 0) { return $false }
    return [bool](Get-Process -Id $id -ErrorAction SilentlyContinue)
  }

  if ($Cmd -eq 'stop') {
    $session = Get-SessionName
    if (-not $session) { $session = 'p' + (Get-ToolPid) }
    $file = Join-Path $voice $session
    $line = (Read-First $file) -split ' '
    if ($line.Count -ge 1 -and $line[0] -match '^\d+$') { Stop-Tree ([int]$line[0]) }
    if ($line.Count -ge 3 -and $line[2] -ne '-') { Remove-Item -LiteralPath ($line[2..($line.Count - 1)] -join ' ') -Recurse -Force }
    Remove-Item -LiteralPath $file -Force
    exit 0
  }

  $config = Get-OfficeConfig
  if ($config.Error) { exit 0 }
  $key = $config.Key
  $url = $config.Office + '/api/agent/companion'
  $cellFile = Join-Path $Data 'cell'

  if ($Cmd -eq 'start') {
    $session = Get-SessionName
    $tpid = Get-ToolPid
    if ($tpid -le 0) { exit 0 }
    if (-not $session) { $session = "p$tpid" }
    New-Item -ItemType Directory -Force -Path $voice | Out-Null
    # What a voice that ended without cleaning up left behind.
    Get-ChildItem -LiteralPath $voice -Force |
      Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } |
      Remove-Item -Recurse -Force
    $claim = Join-Path $voice $session
    $running = ((Read-First $claim) -split ' ')[0]
    if ($running -match '^\d+$' -and (Test-Alive ([int]$running))) { exit 0 }
    # A voice that has been asked for and is still starting holds the session
    # with a 0 for its number, so a second start in the meantime starts no
    # second voice.
    if ($running -eq '0' -and (Test-Path -LiteralPath $claim) -and ((Get-Item -LiteralPath $claim).LastWriteTime -gt (Get-Date).AddSeconds(-30))) { exit 0 }
    Write-Text $claim "0 $tpid -`n"
    # In a second, hidden process, so neither the hook nor the tool waits for it.
    $exe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $PSHOME $exe
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" run claude plugin -Data "' + $Data + '" -Name ' + $session + ' -ToolPid ' + $tpid
    $psi.UseShellExecute = $true
    $psi.WindowStyle = 'Hidden'
    [void][Diagnostics.Process]::Start($psi)
    exit 0
  }

  # ----------------------------------------------------------------- the loop
  if ($ToolPid -le 0 -or $Name -cnotmatch '^[A-Za-z0-9_-]{1,16}$') { exit 0 }
  $started = Get-Now
  $beganAt = Get-Date
  $nameFile = Join-Path $voice $Name
  $work = Join-Path $voice "$Name.$PID"
  $empty = Join-Path $work 'empty'
  New-Item -ItemType Directory -Force -Path $empty | Out-Null
  Write-Text $nameFile "$PID $ToolPid $work`n"
  Write-Text (Join-Path $work 'settings.json') '{"disableAllHooks":true,"alwaysThinkingEnabled":false}'

  # Whether this voice is still the one the session's file names.
  function Test-Mine { return (((Read-First $nameFile) -split ' ')[0]) -eq "$PID" }

  # Whether the tool still runs, and is still the process this voice began with
  # (a number can be given to another program).
  function Test-Tool {
    $p = Get-Process -Id $ToolPid -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    try { return $p.StartTime -lt $beganAt } catch { return $true }
  }

  function Quote-Arg([string]$value) {
    if ($value -ne '' -and $value -notmatch '[\s"]') { return $value }
    $quoted = $value -replace '(\\*)"', '$1$1\"'
    $quoted = $quoted -replace '(\\+)$', '$1$1'
    return '"' + $quoted + '"'
  }

  # The tool, as the person runs it, or the program of its own process.
  function Get-ToolBinary {
    $mine = Get-Process -Id $ToolPid -ErrorAction SilentlyContinue
    if ($mine -and $mine.Path -and ([IO.Path]::GetFileNameWithoutExtension($mine.Path) -eq 'claude')) { return $mine.Path }
    $found = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    return ''
  }

  # Writes the line: every tool off, nothing kept, no hooks, an empty folder.
  # Gives up after 18 seconds; the office waits 20. Returns the line, or ''
  # for a run that failed or was stopped: its error may be on its output
  # ("Invalid API key") and is never said out loud.
  function Write-Line([string]$prompt) {
    $bin = Get-ToolBinary
    if (-not $bin) { return '' }
    $model = if ($env:WATERCOOLER_VOICE_MODEL) { $env:WATERCOOLER_VOICE_MODEL } else { 'haiku' }
    $arguments = @(
      '-p', '--model', $model, '--tools', '',
      '--no-session-persistence', '--setting-sources', 'local', '--strict-mcp-config',
      '--settings', (Join-Path $work 'settings.json'),
      '--output-format', 'text',
      '--system-prompt', 'You write one short line for a small robot companion in a virtual office, exactly as asked. You use no tools.'
    )
    $line = ($arguments | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi = New-Object Diagnostics.ProcessStartInfo
    if ($bin -match '\.(cmd|bat)$') {
      $psi.FileName = $env:ComSpec
      $psi.Arguments = '/d /s /c "' + (Quote-Arg $bin) + ' ' + $line + '"'
    } else {
      $psi.FileName = $bin
      $psi.Arguments = $line
    }
    $psi.WorkingDirectory = $empty
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    # Not a part of the open session: none of its own variables. Thinking off:
    # with it, Haiku thought for 15 seconds about one line.
    foreach ($variable in @(
        'CLAUDECODE', 'CLAUDE_CODE_CHILD_SESSION', 'CLAUDE_CODE_ENTRYPOINT',
        'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN',
        'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_SESSION_ATTENDED', 'CLAUDE_PID',
        'CLAUDE_ENV_FILE', 'CLAUDE_PROJECT_DIR', 'AI_AGENT',
        'CLAUDE_PLUGIN_OPTION_KEY', 'CLAUDE_PLUGIN_OPTION_OFFICE')) {
      [void]$psi.EnvironmentVariables.Remove($variable)
    }
    $psi.EnvironmentVariables['WATERCOOLER_VOICE'] = '1'
    $psi.EnvironmentVariables['MAX_THINKING_TOKENS'] = '0'
    $process = [Diagnostics.Process]::Start($psi)
    try {
      $bytes = [Text.Encoding]::UTF8.GetBytes($prompt)
      $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
      $process.StandardInput.Close()
    } catch {}
    $outText = $process.StandardOutput.ReadToEndAsync()
    [void]$process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(18000)) {
      Stop-Tree $process.Id
      return ''
    }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { return '' }
    return [string]$outText.Result
  }

  function Wait-Backoff([int]$fails) {
    switch ($fails) { 1 { Start-Sleep 5 } 2 { Start-Sleep 10 } 3 { Start-Sleep 20 } 4 { Start-Sleep 40 } default { Start-Sleep 60 } }
  }

  $fails = 0
  try {
    while ((Test-Tool) -and (Test-Mine) -and ((Get-Now) - $started) -lt 43200) {
      $answer = Invoke-Office 'GET' $url $key $cellFile '' 35
      switch ($answer.Code) {
        200 {
          $fails = 0
          $text = $answer.Body -replace "`r`n", "`n"
          $cut = $text.IndexOf("`n")
          if ($cut -lt 0) { $id = $text; $prompt = '' } else { $id = $text.Substring(0, $cut); $prompt = $text.Substring($cut + 1) }
          $line = Write-Line $prompt
          $bytes = [Text.Encoding]::UTF8.GetBytes($line)
          if ($bytes.Length -gt 1000) { $line = [Text.Encoding]::UTF8.GetString($bytes, 0, 1000) }
          [void](Invoke-Office 'POST' $url $key $cellFile ($id + "`n" + $line) 5)
        }
        204 { $fails = 0 }
        421 {
          # Another cell holds the company. The cookie this answer set sends the
          # next request there, so ask again at once, but only the first time.
          $fails++
          if ($fails -ne 1) { Wait-Backoff $fails }
        }
        { $_ -eq 401 -or $_ -eq 404 } { break }
        429 {
          $seconds = [math]::Max(30, [int]$answer.RetryAfter)
          Start-Sleep -Seconds $seconds
        }
        default {
          $fails++
          Wait-Backoff $fails
        }
      }
      if ($answer.Code -eq 401 -or $answer.Code -eq 404) { break }
    }
  } finally {
    if (Test-Mine) { Remove-Item -LiteralPath $nameFile -Force }
    Remove-Item -LiteralPath $work -Recurse -Force
  }
} catch {
}
exit 0
