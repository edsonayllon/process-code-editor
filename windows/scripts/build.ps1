#Requires -Version 7.2
<#
.SYNOPSIS
  Builds the Windows app from source and, with -Install, installs it for this user.

.DESCRIPTION
  A local build is version 0.0.0 and unsigned, so it never updates itself (as on the Mac) and
  SmartScreen may warn the first time it runs. The installer is left at build\ProcessCode-Setup.exe.
  Each step has a time limit.
#>
param([switch]$Install)

$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
Set-Location $windows
$logs = Join-Path $windows "build\logs"
New-Item -ItemType Directory -Force -Path $logs | Out-Null

function Invoke-Limited([string]$name, [int]$seconds, [string]$command) {
  $log = Join-Path $logs "$name.log"
  Write-Host "→ $name (limit $seconds s)"
  $process = Start-Process -FilePath "cmd.exe" -ArgumentList @("/d", "/c", $command) -NoNewWindow -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  if (-not $process.WaitForExit($seconds * 1000)) {
    & taskkill /PID $process.Id /T /F | Out-Null
    throw "$name didn't finish within $seconds seconds and was stopped. Log: $log"
  }
  if ($process.ExitCode -ne 0) {
    Get-Content $log, "$log.err" -Tail 40 -ErrorAction SilentlyContinue
    throw "$name failed (exit $($process.ExitCode)). Log: $log"
  }
}

if (-not (Test-Path "node_modules")) { Invoke-Limited "npm-ci" 600 "npm ci" }
Invoke-Limited "tauri-build" 1800 "npx tauri build"

$setup = Get-ChildItem "src-tauri\target\release\bundle\nsis" -Filter "*-setup.exe" | Sort-Object LastWriteTime | Select-Object -Last 1
$target = Join-Path $windows "build\ProcessCode-Setup.exe"
Copy-Item $setup.FullName $target -Force
Write-Host "Built $target"

if ($Install) {
  $installer = Start-Process -FilePath $target -ArgumentList "/P" -PassThru
  if (-not $installer.WaitForExit(300000)) { $installer.Kill(); throw "The installer didn't finish within 5 minutes." }
  Write-Host "Installed. Start it from the Start menu, or: ProcessCode C:\path\to\folder"
}
