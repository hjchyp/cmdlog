# cmdlog PowerShell library + CLI.
# Dot-sourced from hook.ps1 for interactive use; also runnable as a script:
#   powershell -NoProfile -ExecutionPolicy Bypass -File cmdlog.ps1 flush
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.
param([Parameter(Position = 0)][string]$Command = '')

$script:CmdlogMarker = [string]([char]0x00AB) + 'redacted' + [string]([char]0x00BB)

function Get-CmdlogDir { Join-Path $HOME '.cmdlog' }

function Get-CmdlogUtf8 { New-Object System.Text.UTF8Encoding($false) }

function Get-CmdlogConfig {
  $cfg = Join-Path (Get-CmdlogDir) 'config.json'
  if (-not (Test-Path -LiteralPath $cfg)) { return $null }
  try {
    return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json)
  } catch { return $null }
}

function Get-CmdlogState {
  $p = Join-Path (Get-CmdlogDir) 'state.json'
  $res = @{ last_attempt = [int64]0; fails = 0 }
  if (-not (Test-Path -LiteralPath $p)) { return $res }
  try {
    $o = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $o.last_attempt) { $res.last_attempt = [int64]$o.last_attempt }
    if ($null -ne $o.fails) { $res.fails = [int]$o.fails }
  } catch { }
  return $res
}

function Set-CmdlogState {
  param([int64]$LastAttempt, [int]$Fails)
  $p = Join-Path (Get-CmdlogDir) 'state.json'
  $txt = '{"last_attempt": ' + $LastAttempt + ', "fails": ' + $Fails + "}`n"
  [System.IO.File]::WriteAllText($p, $txt, (Get-CmdlogUtf8))
}

# Returns the redacted command, or $null if the whole record must be dropped.
function Invoke-CmdlogRedact {
  param([string]$Text)
  if ($null -eq $Text) { return $null }
  if ($Text -match '-----BEGIN [A-Z ]*PRIVATE KEY-----') { return $null }
  $r = $script:CmdlogMarker
  $kw = '(?:password|passwd|pwd|secret|token|api[_-]?key|credential|authorization)'
  $opts = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
  $out = $Text
  $scheme = '(?:bearer|basic|token|digest|negotiate)'
  $val = '("[^"]*"|''[^'']*''|[^ \t"]+)'
  $kvPrefix = '([A-Za-z0-9_.-]*' + $kw + '[A-Za-z0-9_.-]*)[ \t]*([=:])[ \t]*'
  $out = [regex]::Replace($out, $kvPrefix + $scheme + '[ \t]+' + $val, ('$1$2' + $r), $opts)
  $out = [regex]::Replace($out, $kvPrefix + $val, ('$1$2' + $r), $opts)
  $out = [regex]::Replace($out, "(--[A-Za-z0-9]*$kw=?[ \t]*)\S+", ('$1' + $r), $opts)
  $out = [regex]::Replace($out, "(sshpass[ \t]+-p[ \t]+)\S+", ('$1' + $r), $opts)
  $out = [regex]::Replace($out, 'AKIA[0-9A-Z]{16}', ('AKIA' + $r), $opts)
  $out = [regex]::Replace($out, 'ghp_[A-Za-z0-9]{36}', ('ghp_' + $r), $opts)
  $out = [regex]::Replace($out, 'sk-[A-Za-z0-9]{20,}', ('sk-' + $r), $opts)
  $out = [regex]::Replace($out, 'xox[baprs]-[A-Za-z0-9-]{10,}', $r, $opts)
  $extra = Join-Path (Get-CmdlogDir) 'redact.extra'
  if (Test-Path -LiteralPath $extra) {
    foreach ($pat in (Get-Content -LiteralPath $extra -Encoding UTF8)) {
      if ([string]::IsNullOrWhiteSpace($pat)) { continue }
      if ($pat.TrimStart().StartsWith('#')) { continue }
      try { $out = [regex]::Replace($out, $pat, $r, $opts) } catch { }
    }
  }
  return $out
}

function Trim-CmdlogQueue {
  $dir = Get-CmdlogDir
  $q = Join-Path $dir 'queue.jsonl'
  if (-not (Test-Path -LiteralPath $q)) { return }
  $fi = Get-Item -LiteralPath $q
  if ($fi.Length -le 0) { return }
  $lines = @(Get-Content -LiteralPath $q -Encoding UTF8)
  if ($lines.Count -le 5000 -and $fi.Length -le 10485760) { return }
  $keep = @($lines | Select-Object -Last 4000)
  [System.IO.File]::WriteAllLines($q, [string[]]$keep, (Get-CmdlogUtf8))
  $msg = '{0} queue trimmed (was {1} lines / {2} bytes, kept 4000 lines)' -f [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'), $lines.Count, $fi.Length
  [System.IO.File]::AppendAllText((Join-Path $dir 'warn.log'), $msg + "`n", (Get-CmdlogUtf8))
}

function Add-CmdlogRecord {
  param([string]$CommandLine, $ExitCode = 0, [string]$ShellName = 'powershell')
  $dir = Get-CmdlogDir
  if (Test-Path -LiteralPath (Join-Path $dir 'disabled')) { return }
  if ([string]::IsNullOrWhiteSpace($CommandLine)) { return }
  $skip = Join-Path $dir 'skip_next'
  if (Test-Path -LiteralPath $skip) {
    Remove-Item -LiteralPath $skip -Force -ErrorAction SilentlyContinue
    return
  }
  $red = Invoke-CmdlogRedact -Text $CommandLine
  if ($null -eq $red -or $red.Length -eq 0) { return }
  if ($red.Length -gt 8192) { $red = $red.Substring(0, 8192) + [string][char]0x2026 + '[truncated]' }
  $ec = 0
  try { $ec = [int]$ExitCode } catch { $ec = 0 }
  if ($null -eq $ExitCode) { $ec = 0 }
  $hostName = $env:COMPUTERNAME
  try { $hostName = [System.Net.Dns]::GetHostName() } catch { }
  $rec = [ordered]@{
    client_msg_id = [guid]::NewGuid().ToString()
    ts_utc        = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    host          = $hostName
    uname         = [Environment]::UserName
    cwd           = (Get-Location).Path
    shell         = $ShellName
    platform      = 'windows'
    command       = $red
    exit_code     = $ec
  }
  $json = $rec | ConvertTo-Json -Compress -Depth 4
  [System.IO.File]::AppendAllText((Join-Path $dir 'queue.jsonl'), $json + "`n", (Get-CmdlogUtf8))
  Trim-CmdlogQueue
}

function Invoke-CmdlogFlush {
  $dir = Get-CmdlogDir
  $q = Join-Path $dir 'queue.jsonl'
  if (-not (Test-Path -LiteralPath $q)) { return $true }
  $all = @(Get-Content -LiteralPath $q -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 })
  if ($all.Count -eq 0) { return $true }
  $cfg = Get-CmdlogConfig
  if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace([string]$cfg.server)) { return $false }
  $server = [string]$cfg.server
  $port = 22
  if ($null -ne $cfg.ssh_port) { $port = [int]$cfg.ssh_port }
  $batch = 200
  if ($null -ne $cfg.batch_max) { $batch = [int]$cfg.batch_max }
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $lock = Join-Path $dir '.flush.lock'
  if (Test-Path -LiteralPath $lock) {
    $lts = [int64]0
    try { $lts = [int64](Get-Content -LiteralPath $lock -Raw) } catch { }
    if (($now - $lts) -lt 90) { return $false }
    Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
  }
  [System.IO.File]::WriteAllText($lock, [string]$now, (Get-CmdlogUtf8))
  $st = Get-CmdlogState
  $out = ''
  $code = 1
  $oldEnc = $global:OutputEncoding
  try {
    $global:OutputEncoding = Get-CmdlogUtf8
    $take = @($all | Select-Object -First $batch)
    $sentCount = $take.Count
    if ($server -eq 'local') {
      $out = ($take | & curl.exe -sS -m 10 -X POST -H 'Content-Type: application/x-ndjson' --data-binary '@-' 'http://127.0.0.1:8090/api/v1/ingest' 2>$null | Out-String)
    } else {
      $sshArgs = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '-o', 'StrictHostKeyChecking=accept-new', '-p', [string]$port, $server)
      $remote = 'curl -sS -m 10 -X POST -H "Content-Type: application/x-ndjson" --data-binary @- http://127.0.0.1:8090/api/v1/ingest'
      $out = ($take | & ssh @sshArgs $remote 2>$null | Out-String)
    }
    $code = $LASTEXITCODE
  } catch {
    $code = 1
  } finally {
    $global:OutputEncoding = $oldEnc
    Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
  }
  if ($code -eq 0 -and $out -match '"accepted"') {
    # drop only the lines actually sent; keep anything appended while we were flushing
    $cur = @(Get-Content -LiteralPath $q -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 })
    if ($cur.Count -gt $sentCount) {
      $rest = @($cur | Select-Object -Skip $sentCount)
      [System.IO.File]::WriteAllLines($q, [string[]]$rest, (Get-CmdlogUtf8))
    } else {
      [System.IO.File]::WriteAllLines($q, [string[]]@(), (Get-CmdlogUtf8))
    }
    Set-CmdlogState -LastAttempt $now -Fails 0
    return $true
  }
  Set-CmdlogState -LastAttempt $now -Fails ($st.fails + 1)
  return $false
}

function Start-CmdlogMaybeFlush {
  $dir = Get-CmdlogDir
  if (Test-Path -LiteralPath (Join-Path $dir 'disabled')) { return }
  $q = Join-Path $dir 'queue.jsonl'
  if (-not (Test-Path -LiteralPath $q)) { return }
  if ((Get-Item -LiteralPath $q).Length -le 0) { return }
  $cfg = Get-CmdlogConfig
  if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace([string]$cfg.server)) { return }
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $st = Get-CmdlogState
  $interval = 10
  if ($null -ne $cfg.flush_interval_sec) { $interval = [int]$cfg.flush_interval_sec }
  if ($st.fails -ge 3 -and $interval -lt 60) { $interval = 60 }
  if (($now - $st.last_attempt) -lt $interval) { return }
  Set-CmdlogState -LastAttempt $now -Fails $st.fails
  $exe = $null
  try { $exe = (Get-Process -Id $PID).Path } catch { }
  if ([string]::IsNullOrEmpty($exe)) { $exe = 'powershell.exe' }
  $script = Join-Path $dir 'cmdlog.ps1'
  try {
    # Start-Process -WindowStyle Hidden still creates a visible console that flashes in PS 5.1
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $script + '" flush'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    [System.Diagnostics.Process]::Start($psi) | Out-Null
  } catch { }
}

function Show-CmdlogStatus {
  $dir = Get-CmdlogDir
  $q = Join-Path $dir 'queue.jsonl'
  $n = 0
  if (Test-Path -LiteralPath $q) {
    $n = @(Get-Content -LiteralPath $q -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 }).Count
  }
  $cfg = Get-CmdlogConfig
  $srv = ''
  if ($null -ne $cfg -and $null -ne $cfg.server) { $srv = [string]$cfg.server }
  $st = Get-CmdlogState
  $stateTxt = '记录中'
  if (Test-Path -LiteralPath (Join-Path $dir 'disabled')) { $stateTxt = '已暂停 (cmdlog on 恢复)' }
  Write-Host 'cmdlog 状态'
  Write-Host ('  目录:     ' + $dir)
  if ($srv) { Write-Host ('  服务器:   ' + $srv) } else { Write-Host '  服务器:   （未配置）' }
  Write-Host ('  记录状态: ' + $stateTxt)
  Write-Host ('  队列积压: ' + $n + ' 条')
  Write-Host ('  上次上报: ' + $st.last_attempt + ' (unix 时间戳)')
  Write-Host ('  连续失败: ' + $st.fails)
}

if ($Command) {
  switch ($Command.ToLower()) {
    'flush' { if (Invoke-CmdlogFlush) { exit 0 } else { exit 1 } }
    'status' { Show-CmdlogStatus; exit 0 }
    'st' { Show-CmdlogStatus; exit 0 }
    default { exit 2 }
  }
}
