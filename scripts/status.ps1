# Says what the Watercooler agent mark last did in this Claude Code, for
# /watercooler:status, on Windows without Git Bash: the same words as
# scripts/status. Reads the plugin's own data folder and whether the pasted
# setup text is also installed. Prints no key, sends nothing.
param([string]$Data = '')

$ErrorActionPreference = 'SilentlyContinue'
if (-not $Data) { $Data = $env:CLAUDE_PLUGIN_DATA }
$configure = '/plugin configure watercooler@watercooler-agents'
$lastFile = if ($Data) { Join-Path $Data 'last' } else { '' }

if (-not $lastFile -or -not (Test-Path -LiteralPath $lastFile)) {
  Write-Output 'No hook of this plugin has run yet. If you installed it in a session that was already open, run /reload-plugins or start a new session, then send a prompt.'
} else {
  $parts = ([string](Get-Content -LiteralPath $lastFile -TotalCount 1)).Trim() -split '\s+'
  $at = 0L
  if ($parts.Count -ge 1) { [void][long]::TryParse($parts[0], [ref]$at) }
  $what = if ($parts.Count -ge 2) { $parts[1] } else { '' }
  $code = if ($parts.Count -ge 3) { $parts[2] } else { '' }
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $ago = [math]::Floor(($now - $at) / 60)
  if ($ago -lt 1) { $when = 'less than a minute ago' }
  elseif ($ago -eq 1) { $when = 'a minute ago' }
  else { $when = "$ago minutes ago" }
  switch ($what) {
    'no-key' { Write-Output "No agent key is set, so nothing is sent ($when). Make a key in Watercooler under Settings, Coding agents, then run $configure and paste it." }
    'not-a-key' { Write-Output "The agent key set here is not a Watercooler agent key, so nothing is sent ($when). It starts with cooler_agent_. Run $configure and paste it again." }
    'not-https' { Write-Output "The office address set here is not an https address, so nothing is sent ($when). Run $configure and fix the office address." }
    default {
      switch ($code) {
        '204' { Write-Output "It works: the office accepted the word `"$what`" $when." }
        '401' { Write-Output "The office refused the key $when, so nothing more is sent until it changes. The key may have been deleted, coding agents may be turned off for your company, or you may have left it. Make a new key in Watercooler under Settings, Coding agents, then run $configure." }
        '404' { Write-Output "The office answered 404 to `"$what`" ${when}: the office address is wrong, or coding agents are turned off on that office. Check the address with $configure." }
        '429' { Write-Output "The office was sent too many signals and asked to slow down ($when). It goes on by itself." }
        '503' { Write-Output "The office could not check the key just then ($when). It goes on by itself." }
        { $_ -eq '000' -or $_ -eq '' } { Write-Output "The office did not answer `"$what`" within 3 seconds ($when). Check the office address with $configure, and your connection." }
        default { Write-Output "The office answered $code to `"$what`" $when." }
      }
    }
  }
}

$settings = Join-Path $env:USERPROFILE '.claude\settings.json'
$pasted = Join-Path $env:USERPROFILE '.watercooler\agent-key'
if ((Test-Path -LiteralPath $pasted) -and (Test-Path -LiteralPath $settings)) {
  $text = Get-Content -LiteralPath $settings -Raw
  if ($text -match 'watercooler[/\\]+agent-signal') {
    Write-Output "The setup text pasted earlier is installed too, so each word is sent twice. To keep only the plugin, delete $pasted`: its hooks then send nothing. To remove it completely, also delete the hooks whose command names .watercooler\agent-signal.ps1 from $settings, and the folder $env:USERPROFILE\.watercooler."
  }
}
exit 0
