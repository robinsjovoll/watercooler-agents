# What the Windows scripts share (agent-signal.ps1, companion-voice.ps1). It is
# dot-sourced, never run by itself, and works in Windows PowerShell 5.1 and
# PowerShell 7. Nothing here prints.

function Write-Text([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Read-First([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return '' }
  $line = Get-Content -LiteralPath $path -TotalCount 1
  if ($null -eq $line) { return '' }
  return ([string]$line).Trim()
}

function Get-Hex([string]$text, [int]$length) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))
  return (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $length)
}

function Get-Now { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

# The key and the office from the plugin's options, checked as the shell
# scripts check them. Error is '', or why nothing may be sent: no-key,
# not-a-key, not-https. The office is its origin only, and https everywhere
# but on this computer, so a key never crosses a network in the clear.
function Get-OfficeConfig {
  $result = New-Object psobject -Property @{ Error = ''; Key = ''; Office = '' }
  $key = ([string]$env:CLAUDE_PLUGIN_OPTION_KEY) -replace '\s', ''
  if (-not $key) { $result.Error = 'no-key'; return $result }
  if ($key -cnotmatch '^cooler_agent_[A-Za-z0-9_-]{43}$') { $result.Error = 'not-a-key'; return $result }
  $office = ([string]$env:CLAUDE_PLUGIN_OPTION_OFFICE) -replace '\s', ''
  if (-not $office) { $office = 'https://app.watercooler.place' }
  if ($office -cnotmatch '^https?://') { $office = "https://$office" }
  $at = $office.IndexOf('://')
  $scheme = $office.Substring(0, $at)
  $hostPart = ($office.Substring($at + 3) -split '[/?#]', 2)[0]
  $office = "${scheme}://${hostPart}"
  $local = '^http://(localhost|127\.0\.0\.1)(:.*)?$'
  if (($office -cnotmatch '^https://.') -and ($office -cnotmatch $local)) {
    $result.Error = 'not-https'
    return $result
  }
  $result.Key = $key
  $result.Office = $office
  return $result
}

# One request to the office. Code is the status, or 0 when the office did not
# answer in time. The cell cookie the office sets (a 421 sends a company to
# another cell) is kept in $cellFile and sent with the next request.
function Invoke-Office([string]$method, [string]$url, [string]$key, [string]$cellFile, [string]$body, [int]$seconds) {
  Add-Type -AssemblyName System.Net.Http
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $result = New-Object psobject -Property @{ Code = 0; Body = ''; RetryAfter = 0 }
  $handler = New-Object System.Net.Http.HttpClientHandler
  $handler.UseCookies = $false
  $client = New-Object System.Net.Http.HttpClient($handler)
  $client.Timeout = [TimeSpan]::FromSeconds($seconds)
  try {
    $verb = New-Object System.Net.Http.HttpMethod($method)
    $request = New-Object System.Net.Http.HttpRequestMessage($verb, $url)
    [void]$request.Headers.TryAddWithoutValidation('Authorization', "Bearer $key")
    $cell = Read-First $cellFile
    if ($cell -cmatch '^[A-Za-z0-9_.-]+=[A-Za-z0-9_.-]*$') {
      [void]$request.Headers.TryAddWithoutValidation('Cookie', $cell)
    }
    if ($method -eq 'POST') {
      $payload = New-Object System.Net.Http.ByteArrayContent(, [Text.Encoding]::UTF8.GetBytes($body))
      $payload.Headers.ContentType = New-Object System.Net.Http.Headers.MediaTypeHeaderValue('text/plain')
      $request.Content = $payload
    }
    $response = $client.SendAsync($request).GetAwaiter().GetResult()
    $result.Code = [int]$response.StatusCode
    if ($method -eq 'GET' -and $result.Code -eq 200) {
      $result.Body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    }
    if ($response.Headers.RetryAfter -and $response.Headers.RetryAfter.Delta) {
      $result.RetryAfter = [int]$response.Headers.RetryAfter.Delta.TotalSeconds
    }
    $cookies = $null
    if ($response.Headers.TryGetValues('Set-Cookie', [ref]$cookies)) {
      $first = ([string]($cookies | Select-Object -First 1) -split ';')[0].Trim()
      if ($first -cmatch '^[A-Za-z0-9_.-]+=[A-Za-z0-9_.-]*$') { Write-Text $cellFile "$first`n" }
    }
    $response.Dispose()
  } catch {
    $result.Code = 0
  } finally {
    $client.Dispose()
  }
  return $result
}
