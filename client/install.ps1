# cmdlog installer for Windows (PowerShell 5.1 / 7+).
# Usage: .\install.ps1 [-Server USER@HOST] [-SshPort 22] [-Yes] [-ProfilePath PATH]
param(
  [string]$Server = '',
  [int]$SshPort = 0,
  [switch]$Yes,
  [string]$ProfilePath = ''
)

$src = $PSScriptRoot
$dest = Join-Path $HOME '.cmdlog'
$marker = '# cmdlog hook'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Read-Cfg {
  $p = Join-Path $dest 'config.json'
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Test-SshOk {
  if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) { return $false }
  $null = & ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -p ([string]$SshPort) $Server 'true' 2>$null
  return ($LASTEXITCODE -eq 0)
}

Write-Host '== cmdlog 安装 =='
Write-Host ('安装目录: ' + $dest)

# 1. 拷贝脚本
New-Item -ItemType Directory -Path $dest -Force | Out-Null
foreach ($f in @('cmdlog.ps1', 'hook.ps1', 'cmdlog.sh', 'hook.bash', 'hook.zsh')) {
  $s = Join-Path $src $f
  if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $dest $f) -Force }
}
Write-Host ('已拷贝脚本到 ' + $dest)

# 2. 配置向导
$cfg = Read-Cfg
$existingServer = ''
$existingPort = 22
$interval = 10
$batch = 200
if ($null -ne $cfg) {
  if ($null -ne $cfg.server) { $existingServer = [string]$cfg.server }
  if ($null -ne $cfg.ssh_port) { $existingPort = [int]$cfg.ssh_port }
  if ($null -ne $cfg.flush_interval_sec) { $interval = [int]$cfg.flush_interval_sec }
  if ($null -ne $cfg.batch_max) { $batch = [int]$cfg.batch_max }
}
if (-not $Server) { $Server = $existingServer }
if (-not $Server) {
  if ($Yes) { Write-Host '错误: 未指定 -Server，且尚无既有配置'; exit 1 }
  $Server = Read-Host '服务器 SSH 地址（如 ubuntu@***.***.***.***）'
}
if (-not $Server) { Write-Host '错误: 服务器地址不能为空'; exit 1 }
if ($SshPort -le 0) { $SshPort = $existingPort }
if ($SshPort -le 0) { $SshPort = 22 }
$cfgObj = [ordered]@{ server = $Server; ssh_port = $SshPort; flush_interval_sec = $interval; batch_max = $batch }
[System.IO.File]::WriteAllText((Join-Path $dest 'config.json'), (($cfgObj | ConvertTo-Json -Compress) + "`n"), $utf8)
Write-Host ('已写入配置: server=' + $Server + ' ssh_port=' + $SshPort)

# 3. 免密连通检查
$hasSsh = [bool](Get-Command ssh -ErrorAction SilentlyContinue)
if (-not $hasSsh) {
  Write-Host '警告: 本机没有 ssh 命令。Windows 10 1809+ 自带 OpenSSH 客户端：设置 → 应用 → 可选功能 → 添加 “OpenSSH 客户端”'
} elseif (Test-SshOk) {
  Write-Host ('免密登录 OK: ssh -p ' + $SshPort + ' ' + $Server)
} else {
  Write-Host ''
  Write-Host ('免密登录尚未就绪: ssh -o BatchMode=yes -p ' + $SshPort + ' ' + $Server + ' 失败')
  Write-Host '请按下面步骤配置（只需一次）:'
  Write-Host @'
  1) 没有密钥的话先生成:   ssh-keygen -t ed25519
  2) 把公钥放到服务器（PowerShell 里执行）:
     Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub" | ssh -p <端口> <user@host> "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
  3) 自检:                 ssh -o BatchMode=yes -p <端口> <user@host> true
'@
  if (-not $Yes) {
    while ($true) {
      $ans = Read-Host '重试(r) / 跳过继续(s) / 退出(q) [r]'
      if (-not $ans) { $ans = 'r' }
      if ($ans -match '^[rR]') {
        if (Test-SshOk) { Write-Host '免密登录 OK'; break }
        Write-Host '仍然失败 — 请检查上面的步骤（可用 ssh -v 排查）'
      } elseif ($ans -match '^[sS]') {
        Write-Host '跳过连通检查，继续安装（之后可运行 cmdlog flush 测试）'
        break
      } elseif ($ans -match '^[qQ]') {
        Write-Host '已退出'
        exit 1
      } else {
        Write-Host '请输入 r / s / q'
      }
    }
  } else {
    Write-Host '（-Yes 模式：告警并继续安装）'
  }
}

# 4. 服务端健康检查（不致命）
if ($hasSsh -and (Test-SshOk)) {
  $health = ''
  try { $health = (& ssh -o BatchMode=yes -o ConnectTimeout=5 -p ([string]$SshPort) $Server 'curl -sS -m 5 http://127.0.0.1:8090/api/v1/health' 2>$null | Out-String).Trim() } catch { }
  if ($health -match '"ok"\s*:\s*true') {
    Write-Host ('服务端在线: ' + $health)
  } else {
    Write-Host '警告: 服务端未响应（ssh 已通，但 127.0.0.1:8090 无响应）— 请确认服务器上 cmdlog 服务已部署并启动'
  }
}

# 5. 安装 PowerShell profile 钩子（幂等 + 备份）
if (-not $ProfilePath) {
  $ProfilePath = $PROFILE
  if (-not $ProfilePath) { $ProfilePath = Join-Path $HOME 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1' }
}
$profDir = Split-Path -Parent $ProfilePath
if ($profDir -and -not (Test-Path -LiteralPath $profDir)) { New-Item -ItemType Directory -Path $profDir -Force | Out-Null }
$already = $false
if (Test-Path -LiteralPath $ProfilePath) {
  $txt = ''
  try { $txt = Get-Content -LiteralPath $ProfilePath -Raw -ErrorAction SilentlyContinue } catch { }
  if ($txt -and $txt.Contains($marker)) { $already = $true }
}
if ($already) {
  Write-Host ('profile 已包含 cmdlog hook，跳过写入: ' + $ProfilePath)
} else {
  if (Test-Path -LiteralPath $ProfilePath) {
    $bak = $ProfilePath + '.bak.' + (Get-Date -Format 'yyyyMMddHHmmss')
    Copy-Item -LiteralPath $ProfilePath -Destination $bak -Force
    Write-Host ('已备份: ' + $bak)
  }
  $line = "`n" + $marker + "`n" + '. "$HOME\.cmdlog\hook.ps1"' + "`n"
  [System.IO.File]::AppendAllText($ProfilePath, $line, $utf8)
  Write-Host ('已向 profile 追加 cmdlog hook: ' + $ProfilePath)
}

# 6. 执行策略检查
$eff = Get-ExecutionPolicy -Scope CurrentUser
if ($eff -eq 'Undefined') { $eff = Get-ExecutionPolicy -Scope LocalMachine }
if ($eff -eq 'Restricted' -or $eff -eq 'AllSigned') {
  Write-Host ''
  Write-Host ('注意: 当前执行策略是 ' + $eff + '，PowerShell 启动时可能不会加载 profile 里的 cmdlog hook。')
  Write-Host '  可执行（用户级、无需管理员、可还原）: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser'
  Write-Host '  还原: Set-ExecutionPolicy Undefined -Scope CurrentUser'
}

# 7. 完成摘要
Write-Host ''
Write-Host '== 安装完成 =='
Write-Host '  · 开一个新的 PowerShell 窗口即可生效；当前窗口可先执行:  . $PROFILE'
Write-Host '  · 查看状态: cmdlog status     立即上报: cmdlog flush'
Write-Host '  · 暂停/恢复记录: cmdlog off / cmdlog on      下一条不记录: cmdlog skip'
Write-Host ('  · 打开网页:   ssh -N -L 8090:127.0.0.1:8090 -p ' + $SshPort + ' ' + $Server)
Write-Host '                然后浏览器访问 http://127.0.0.1:8090'
