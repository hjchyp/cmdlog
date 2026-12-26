# cmdlog PowerShell hook — dot-sourced from $PROFILE (installer appends one line).
# Wraps the prompt function; records each history entry after it finishes.

if (-not $global:__cmdlog_loaded) {
  $global:__cmdlog_loaded = $true

  . (Join-Path $HOME '.cmdlog\cmdlog.ps1')

  if (-not (Get-Variable -Name __cmdlog_orig_prompt -Scope Global -ErrorAction SilentlyContinue)) {
    $global:__cmdlog_orig_prompt = $function:prompt
  }
  $global:__cmdlog_last_hist = -1

  function global:prompt {
    # capture $? / $LASTEXITCODE before any other statement resets them
    $__cmdlog_ok = $?
    $__cmdlog_le = $LASTEXITCODE
    $__cmdlog_ec = 0
    if (-not $__cmdlog_ok) {
      if ($__cmdlog_le -is [int] -and $__cmdlog_le -ne 0) { $__cmdlog_ec = $__cmdlog_le } else { $__cmdlog_ec = 1 }
    }
    try {
      $__cmdlog_h = Get-History -Count 1 -ErrorAction SilentlyContinue
      $__cmdlog_id = 0
      if ($null -ne $__cmdlog_h) { $__cmdlog_id = [int]$__cmdlog_h.Id }
      if ($global:__cmdlog_last_hist -eq -1) {
        $global:__cmdlog_last_hist = $__cmdlog_id
      } elseif ($__cmdlog_id -gt $global:__cmdlog_last_hist) {
        $global:__cmdlog_last_hist = $__cmdlog_id
        Add-CmdlogRecord -CommandLine $__cmdlog_h.CommandLine -ExitCode $__cmdlog_ec -ShellName 'powershell'
        Start-CmdlogMaybeFlush
      }
    } catch { }
    if ($null -ne $global:__cmdlog_orig_prompt) {
      & $global:__cmdlog_orig_prompt
    } else {
      "PS $($executionContext.SessionState.Path.CurrentLocation)> "
    }
  }

  function global:cmdlog {
    param([Parameter(Position = 0)][string]$Sub = 'status')
    $dir = Get-CmdlogDir
    switch ($Sub.ToLower()) {
      'status' { Show-CmdlogStatus }
      'st' { Show-CmdlogStatus }
      'flush' {
        if (Invoke-CmdlogFlush) { Write-Host '上报成功' } else { Write-Host '上报失败（检查网络 / ssh 免密 / 服务端是否在跑）' }
      }
      'skip' {
        [System.IO.File]::WriteAllText((Join-Path $dir 'skip_next'), '', (Get-CmdlogUtf8))
        Write-Host '下一条命令不会被记录'
      }
      'on' {
        Remove-Item -LiteralPath (Join-Path $dir 'disabled') -Force -ErrorAction SilentlyContinue
        Write-Host '已恢复记录'
      }
      'off' {
        [System.IO.File]::WriteAllText((Join-Path $dir 'disabled'), '', (Get-CmdlogUtf8))
        Write-Host '已暂停记录（cmdlog on 恢复）'
      }
      default { Write-Host '用法: cmdlog status|flush|skip|on|off' }
    }
  }
}
