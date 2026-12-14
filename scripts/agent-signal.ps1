# Watercooler agent mark for Claude Code on Windows, without Git Bash.
#
# The same job as scripts/agent-signal, for Windows PowerShell 5.1 and
# PowerShell 7. A hook runs this with one fixed word: working, waiting, done
# or gone. It tells your Watercooler office that word and a short hash of the
# session id, and nothing else: no prompt, no file name, no code, no command.
#
# The key comes from the plugin's "Agent key" option, which Claude Code keeps
# in its credential store and hands to hooks as CLAUDE_PLUGIN_OPTION_KEY.
# What the script remembers between calls (the last word of each session, the
# cell cookie, what the office last answered) is in the plugin's data folder,
# which Claude Code deletes when the plugin is uninstalled. The folder is
# given as the second argument, because PowerShell hooks may not be handed a
# variable whose value holds a backslash; CLAUDE_PLUGIN_DATA is the fallback.
#
# It never prints, never fails the hook (always exits 0) and never makes
# Claude Code wait for the office: it decides at once and starts itself again,
# hidden, to send, giving up after 3 seconds.

param(
  [string]$Word = '',
  [string]$Data = '',
  [string]$Tag = '',
  [switch]$Send
)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

try {
  . (Join-Path $PSScriptRoot 'lib.ps1')
  if (@('working', 'waiting', 'done', 'gone') -notcontains $Word) { exit 0 }
  # The companion's voice runs Claude Code to write a line: not your agent
  # working, so nothing is sent for it.
  if ($env:WATERCOOLER_VOICE) { exit 0 }

  if (-not $Data) { $Data = $env:CLAUDE_PLUGIN_DATA }
  if (-not $Data) { exit 0 }
  $dir = $Data
  $stateDir = Join-Path $dir 'state'
  if (-not (Test-Path -LiteralPath $stateDir)) {
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
  }

  # What the office last answered, or why nothing was sent, for
  # /watercooler:status. A time and a few words; never the key.
  function Note([string]$what) {
    Write-Text (Join-Path $dir 'last') ("{0} {1}`n" -f (Get-Now), $what)
  }

  $config = Get-OfficeConfig
  if ($config.Error) { Note $config.Error; exit 0 }
  $key = $config.Key
  $office = $config.Office
  $url = "$office/api/agent/signal"

  # After a 401 nothing more is sent until the key or the address changes.
  # `off` holds a checksum of the two that were refused, not the key.
  $sum = Get-Hex "$key $url" 12
  $offFile = Join-Path $dir 'off'
  if ((Read-First $offFile) -eq $sum) { exit 0 }

  # The session id, from the first "session_id" in the hook's input, read no
  # further than 4 kB. Only its checksum leaves this computer, as the tag that
  # tells two sessions apart.
  if (-not $Send) {
    $text = ''
    if ([Console]::IsInputRedirected) {
      $text = [Console]::In.ReadToEnd()
      if ($text.Length -gt 4096) { $text = $text.Substring(0, 4096) }
    }
    if ($text -match '"session_id"\s*:\s*"([^"]*)"') { $Tag = Get-Hex $Matches[1] 12 }
  }
  if ($Tag -cnotmatch '^[A-Za-z0-9_-]{0,16}$') { $Tag = '' }
  $name = if ($Tag) { $Tag } else { 'none' }
  $state = Join-Path $stateDir $name

  # A word is sent only when it differs from the last one sent for this
  # session with this key and address, or when 10 minutes have passed, so a
  # long run of tool calls costs one signal and a new key starts afresh.
  if (-not $Send -and $Word -ne 'gone') {
    $now = Get-Now
    $last = (Read-First $state) -split ' '
    if ($last.Count -ge 3 -and $last[0] -eq $Word -and $last[2] -eq $sum) {
      $was = 0L
      [void][long]::TryParse($last[1], [ref]$was)
      if (($now - $was) -lt 600) { exit 0 }
    }
    Write-Text $state "$Word $now $sum`n"
  }

  # Decide now, send from a second, hidden process that this one does not
  # wait for: the end of a session has 1.5 seconds and starting PowerShell
  # takes up to 0.8 of them, and no other word may hold Claude Code either.
  # A word that changes nothing never gets here, so a long run of tool calls
  # starts no second process.
  if (-not $Send) {
    $exe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $PSHOME $exe
    $line = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" ' + $Word + ' -Data "' + $dir + '"'
    if ($Tag) { $line += ' -Tag ' + $Tag }
    $psi.Arguments = $line + ' -Send'
    # ShellExecute gives the new process none of this one's pipes, so the tool
    # is not held by it; it keeps this process's environment, the key included.
    $psi.UseShellExecute = $true
    $psi.WindowStyle = 'Hidden'
    [void][Diagnostics.Process]::Start($psi)
    exit 0
  }

  $cellFile = Join-Path $dir 'cell'

  function Deliver {
    $body = if ($Tag) { "$Word $Tag" } else { $Word }
    $code = (Invoke-Office 'POST' $url $key $cellFile $body 3).Code
    # Another cell holds this company: keep the cookie it set and ask again.
    if ($code -eq 421) { $code = (Invoke-Office 'POST' $url $key $cellFile $body 3).Code }
    if ($code -eq 401) { Write-Text $offFile "$sum`n" }
    # A key the office takes again: forget the refused one.
    if ($code -eq 204 -and (Test-Path -LiteralPath $offFile)) { Remove-Item -LiteralPath $offFile -Force }
    Note ("{0} {1}" -f $Word, ('{0:000}' -f $code))
    Get-ChildItem -LiteralPath $stateDir -File |
      Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } |
      Remove-Item -Force
  }

  # One send at a time, so two words close together arrive in order; a word a
  # later call has already replaced is not sent at all.
  $lock = 'Local\Watercooler-' + (Get-Hex $dir 8)
  $mutex = New-Object Threading.Mutex($false, $lock)
  $held = $false
  try { $held = $mutex.WaitOne(8000) } catch [Threading.AbandonedMutexException] { $held = $true }
  if ($held) {
    try {
      $latest = ((Read-First $state) -split ' ')[0]
      if ($Word -eq 'gone') {
        Deliver
        if (Test-Path -LiteralPath $state) { Remove-Item -LiteralPath $state -Force }
      } elseif ($latest -eq $Word) {
        Deliver
      }
    } finally {
      $mutex.ReleaseMutex()
    }
  }
} catch {
}
exit 0
