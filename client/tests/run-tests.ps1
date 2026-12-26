# cmdlog PowerShell client tests. Run: powershell -NoProfile -ExecutionPolicy Bypass -File client/tests/run-tests.ps1
# (with USERPROFILE pointing at a temp dir, so the real ~/.cmdlog is untouched; also set
#  PSModuleAnalysisCachePath into that temp dir, otherwise PS 5.1 may create .\Microsoft in the cwd)
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$script:Pass = 0
$script:Fail = 0
function Ok($m) { $script:Pass++; Write-Host "ok   - $m" }
function Bad($m, $d) { $script:Fail++; Write-Host "FAIL - $m ($d)" }
function AssertEq($got, $want, $m) {
  if ($got -ceq $want) { Ok $m } else { Bad $m ("got: [" + $got + "] want: [" + $want + "]") }
}
function AssertContains($got, $sub, $m) {
  if ($got -like ('*' + $sub + '*')) { Ok $m } else { Bad $m ("got: [" + $got + "] want substring [" + $sub + "]") }
}
function AssertNotContains($got, $sub, $m) {
  if ($got -notlike ('*' + $sub + '*')) { Ok $m } else { Bad $m ("still contains: [" + $sub + "]") }
}

$client = Split-Path -Parent $PSScriptRoot
$origPath = $env:PATH

$fakeBin = Join-Path ([System.IO.Path]::GetTempPath()) ("cmdlog-fake-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fakeBin | Out-Null
$fakeSsh = @'
@echo off
findstr "^" > "%FAKE_SSH_CAPTURE%"
if "%FAKE_SSH_MODE%"=="ok" (echo {"accepted": 1, "duplicates": 0, "skipped": 0} & exit /b 0)
exit /b 255
'@
Set-Content -Path (Join-Path $fakeBin 'ssh.cmd') -Value $fakeSsh -Encoding Ascii

function New-Home {
  # $HOME is read-only: the runner launches us with USERPROFILE pointing at a temp dir.
  $d = Join-Path $HOME '.cmdlog'
  if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
  New-Item -ItemType Directory -Path $d -Force | Out-Null
  Set-Content -Path (Join-Path $d 'config.json') -Value '{"server": "test@example.invalid", "ssh_port": 22, "flush_interval_sec": 10, "batch_max": 200}' -Encoding Ascii
  Set-Content -Path (Join-Path $d 'state.json') -Value '{"last_attempt": 9999999999, "fails": 0}' -Encoding Ascii
  $env:PATH = $fakeBin + ';' + $origPath
  $env:FAKE_SSH_MODE = 'ok'
  $env:FAKE_SSH_CAPTURE = (Join-Path $d 'captured.jsonl')
  Set-Content -Path $env:FAKE_SSH_CAPTURE -Value '' -Encoding Ascii
}
function QCount {
  $q = Join-Path $HOME '.cmdlog\queue.jsonl'
  if (-not (Test-Path -LiteralPath $q)) { return 0 }
  return @(Get-Content -LiteralPath $q -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 }).Count
}

. (Join-Path $client 'cmdlog.ps1')
$m = [string]([char]0x00AB) + 'redacted' + [string]([char]0x00BB)

Write-Host '== redaction =='
New-Home
AssertEq (Invoke-CmdlogRedact -Text 'echo hello') 'echo hello' 'plain command untouched'
AssertEq (Invoke-CmdlogRedact -Text 'echo token=abc') ('echo token=' + $m) 'token= masked'
AssertEq (Invoke-CmdlogRedact -Text 'ls -la /etc/passwd') 'ls -la /etc/passwd' 'passwd without = untouched'
AssertEq (Invoke-CmdlogRedact -Text 'mysql -u root password=hunter2') ('mysql -u root password=' + $m) 'password= masked'
AssertEq (Invoke-CmdlogRedact -Text 'export PASSWORD="my pass"') ('export PASSWORD=' + $m) 'quoted value masked as a whole'
AssertEq (Invoke-CmdlogRedact -Text 'curl -H "Authorization: Bearer xyz987"') ('curl -H "Authorization:' + $m + '"') 'Bearer token masked, quote kept'
AssertEq (Invoke-CmdlogRedact -Text 'myapp --token=abc123 --run') ('myapp --token=' + $m + ' --run') '--token= masked, next flag kept'
AssertNotContains (Invoke-CmdlogRedact -Text 'sshpass -p secret123 ssh root@1.2.3.4') 'secret123' 'sshpass -p masked'
AssertNotContains (Invoke-CmdlogRedact -Text 'aws s3 ls --ak AKIAABCDEFGHIJKLMNOP') 'AKIAABCDEFGHIJKLMNOP' 'AKIA masked'
AssertNotContains (Invoke-CmdlogRedact -Text 'export GH=ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789') 'ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789' 'ghp_ masked'
AssertNotContains (Invoke-CmdlogRedact -Text 'echo sk-abcdefghijklmnopqrstuvwxyz123456') 'sk-abcdefghijklmnopqrstuvwxyz123456' 'sk- masked'
AssertNotContains (Invoke-CmdlogRedact -Text 'curl -H xoxb-1234567890-abcdefghij') 'xoxb-1234567890-abcdefghij' 'slack token masked'
$pk = Invoke-CmdlogRedact -Text 'echo -----BEGIN RSA PRIVATE KEY-----'
if ($null -eq $pk) { Ok 'private key header => drop (null)' } else { Bad 'private key header => drop' $pk }
Set-Content -Path (Join-Path $HOME '.cmdlog\redact.extra') -Value 'mysecret[0-9]+' -Encoding Ascii
AssertNotContains (Invoke-CmdlogRedact -Text 'echo mysecret42') 'mysecret42' 'redact.extra applied'
AssertEq (Invoke-CmdlogRedact -Text 'echo mysecretXYZ') 'echo mysecretXYZ' 'redact.extra non-matching untouched'
Remove-Item -LiteralPath (Join-Path $HOME '.cmdlog\redact.extra') -ErrorAction SilentlyContinue

Write-Host '== record / queue =='
New-Home
Add-CmdlogRecord -CommandLine 'echo hello' -ExitCode 0 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine 'echo "quoted" back\slash' -ExitCode 7 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine 'echo token=abc' -ExitCode 0 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine ('echo ' + ('x' * 9000)) -ExitCode 0 -ShellName 'powershell'
$q = Join-Path $HOME '.cmdlog\queue.jsonl'
$lines = @(Get-Content -LiteralPath $q -Encoding UTF8)
AssertEq $lines.Count 4 '4 records queued'
$r0 = $lines[0] | ConvertFrom-Json
AssertEq $r0.command 'echo hello' 'command field'
AssertEq $r0.exit_code 0 'exit_code 0'
AssertEq $r0.shell 'powershell' 'shell field'
AssertEq $r0.platform 'windows' 'platform field'
if ($r0.client_msg_id -match '^[0-9a-f-]{36}$') { Ok 'client_msg_id is a uuid' } else { Bad 'client_msg_id is a uuid' $r0.client_msg_id }
if ($r0.ts_utc -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') { Ok 'ts_utc format' } else { Bad 'ts_utc format' $r0.ts_utc }
if ($r0.host -and $r0.uname -and $r0.cwd) { Ok 'host/uname/cwd present' } else { Bad 'host/uname/cwd present' $lines[0] }
$r1 = $lines[1] | ConvertFrom-Json
AssertEq $r1.command 'echo "quoted" back\slash' 'quotes and backslash roundtrip'
AssertEq $r1.exit_code 7 'exit_code 7'
$r2 = $lines[2] | ConvertFrom-Json
AssertEq $r2.command ('echo token=' + $m) 'redacted before enqueue'
$r3 = $lines[3] | ConvertFrom-Json
if ($r3.command.Length -eq (8192 + 12) -and $r3.command.EndsWith('[truncated]')) { Ok '8192 truncation' } else { Bad '8192 truncation' $r3.command.Length }
$raw = [System.IO.File]::ReadAllBytes($q)
if ($raw[0] -eq 0x7B) { Ok 'queue has no BOM' } else { Bad 'queue has no BOM' $raw[0] }

Write-Host '== skip / off / on =='
New-Home
Set-Content -Path (Join-Path $HOME '.cmdlog\skip_next') -Value '' -Encoding Ascii
Add-CmdlogRecord -CommandLine 'echo skipped' -ExitCode 0 -ShellName 'powershell'
AssertEq (QCount) 0 'skip_next drops one command'
if (-not (Test-Path -LiteralPath (Join-Path $HOME '.cmdlog\skip_next'))) { Ok 'skip_next flag consumed' } else { Bad 'skip_next flag consumed' '' }
Add-CmdlogRecord -CommandLine 'echo kept' -ExitCode 0 -ShellName 'powershell'
AssertEq (QCount) 1 'next command recorded again'
Set-Content -Path (Join-Path $HOME '.cmdlog\disabled') -Value '' -Encoding Ascii
Add-CmdlogRecord -CommandLine 'echo dropped' -ExitCode 0 -ShellName 'powershell'
AssertEq (QCount) 1 'disabled pauses recording'
Remove-Item -LiteralPath (Join-Path $HOME '.cmdlog\disabled')
Add-CmdlogRecord -CommandLine 'echo back' -ExitCode 0 -ShellName 'powershell'
AssertEq (QCount) 2 'resumes after disabled removed'

Write-Host '== queue trim =='
New-Home
$q = Join-Path $HOME '.cmdlog\queue.jsonl'
$arr = New-Object string[] 5005
for ($i = 0; $i -lt 5005; $i++) { $arr[$i] = '{"x":1}' }
[System.IO.File]::WriteAllLines($q, $arr, (Get-CmdlogUtf8))
Trim-CmdlogQueue
AssertEq (QCount) 4000 'queue trimmed to 4000 lines'

Write-Host '== flush =='
New-Home
Add-CmdlogRecord -CommandLine 'echo one' -ExitCode 0 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine 'echo two' -ExitCode 0 -ShellName 'powershell'
$okFlush = Invoke-CmdlogFlush
AssertEq $okFlush $true 'flush ok returns true'
AssertEq (QCount) 0 'queue emptied after flush'
AssertEq (@(Get-Content -LiteralPath $env:FAKE_SSH_CAPTURE -Encoding UTF8).Count) 2 'both records handed to ssh stdin'
$st = Get-Content -LiteralPath (Join-Path $HOME '.cmdlog\state.json') -Raw
AssertContains $st '"fails": 0' 'state fails reset to 0'

New-Home
Add-CmdlogRecord -CommandLine 'echo one' -ExitCode 0 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine 'echo two' -ExitCode 0 -ShellName 'powershell'
Add-CmdlogRecord -CommandLine 'echo three' -ExitCode 0 -ShellName 'powershell'
Set-Content -Path (Join-Path $HOME '.cmdlog\config.json') -Value '{"server": "test@example.invalid", "ssh_port": 22, "flush_interval_sec": 10, "batch_max": 2}' -Encoding Ascii
$okFlush = Invoke-CmdlogFlush
AssertEq $okFlush $true 'batch flush returns true'
AssertEq (QCount) 1 'batch_max=2 leaves 1 line'
AssertContains (Get-Content -LiteralPath (Join-Path $HOME '.cmdlog\queue.jsonl') -Raw) 'echo three' 'leftover is the 3rd record'

New-Home
Add-CmdlogRecord -CommandLine 'echo one' -ExitCode 0 -ShellName 'powershell'
$env:FAKE_SSH_MODE = 'fail'
$okFlush = Invoke-CmdlogFlush
AssertEq $okFlush $false 'flush failure returns false'
AssertEq (QCount) 1 'queue retained on failure'
AssertContains (Get-Content -LiteralPath (Join-Path $HOME '.cmdlog\state.json') -Raw) '"fails": 1' 'state fails incremented'
$env:FAKE_SSH_MODE = 'ok'
$okFlush = Invoke-CmdlogFlush
AssertEq $okFlush $true 'flush recovers after failure'
AssertEq (QCount) 0 'queue emptied after recovery'

Write-Host '== hook.ps1 (real console session) =='
# Get-History only works in interactive sessions, so drive a real (hidden) console.
New-Home
$profDir = Join-Path $HOME 'Documents\WindowsPowerShell'
New-Item -ItemType Directory -Path $profDir -Force | Out-Null
Copy-Item (Join-Path $client 'cmdlog.ps1') (Join-Path $HOME '.cmdlog\cmdlog.ps1')
Copy-Item (Join-Path $client 'hook.ps1') (Join-Path $HOME '.cmdlog\hook.ps1')
Set-Content -Path (Join-Path $profDir 'Microsoft.PowerShell_profile.ps1') -Value '. "$HOME\.cmdlog\hook.ps1"' -Encoding Ascii
$q = Join-Path $HOME '.cmdlog\queue.jsonl'
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
$psi.Arguments = '-NoLogo -NoExit'
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.CreateNoWindow = $true
$psi.EnvironmentVariables['USERPROFILE'] = $HOME
$psi.EnvironmentVariables['LOCALAPPDATA'] = (New-Item -ItemType Directory -Path (Join-Path $HOME 'AppData\Local') -Force).FullName
$psi.WorkingDirectory = $HOME
$p = [System.Diagnostics.Process]::Start($psi)
$p.StandardInput.WriteLine("Write-Output 'hook-from-console'")
$p.StandardInput.WriteLine('cmd /c exit 3')
$p.StandardInput.WriteLine('exit')
$p.StandardInput.Close()
$null = $p.StandardOutput.ReadToEnd()
$null = $p.StandardError.ReadToEnd()
$p.WaitForExit(20000) | Out-Null
$recs = @()
if (Test-Path -LiteralPath $q) {
  $recs = @(Get-Content -LiteralPath $q -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 } | ForEach-Object { $_ | ConvertFrom-Json })
}
AssertEq $recs.Count 2 'console hook: 2 records (exit not recorded, no duplicates)'
$okRec = $recs | Where-Object { $_.command -like '*hook-from-console*' } | Select-Object -First 1
if ($null -ne $okRec -and $okRec.exit_code -eq 0 -and $okRec.shell -eq 'powershell' -and $okRec.platform -eq 'windows') {
  Ok 'console hook recorded command with shell/platform/exit_code 0'
} else {
  Bad 'console hook recorded command with shell/platform/exit_code 0' ($okRec | ConvertTo-Json -Compress)
}
$failRec = $recs | Where-Object { $_.command -like '*exit 3*' } | Select-Object -First 1
if ($null -ne $failRec -and $failRec.exit_code -eq 3) { Ok 'console hook captured exit_code 3' } else { Bad 'console hook captured exit_code 3' ($failRec | ConvertTo-Json -Compress) }

$env:PATH = $origPath

Write-Host ''
Write-Host ("PASS=" + $script:Pass + " FAIL=" + $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
