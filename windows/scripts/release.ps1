#Requires -Version 7.2
<#
.SYNOPSIS
  Builds, signs and attaches the Windows installer to a release the Mac has already cut.

.DESCRIPTION
  Runs by hand on the Windows PC, never in CI. The Mac's scripts/release.sh decides the version,
  tags vX.Y.Z on the release branch and publishes the GitHub release; check out release at that tag
  and run this right afterwards. It tests, builds the installer at the tag's version, signs it
  (Authenticode, and the updater's own signature), writes latest.json, the feed installed copies
  read, and uploads both to the release.

  Needs once per PC:
    - The updater's private key at $env:USERPROFILE\.tauri\process-code.key (or the path in
      TAURI_SIGNING_PRIVATE_KEY), with its .pub beside it matching the pubkey in tauri.conf.json.
      Make it once, ever: npx tauri signer generate -w $env:USERPROFILE\.tauri\process-code.key
      Keep a copy somewhere safe: without it no installed copy can be updated again.
    - An Authenticode signing command in PC_SIGN_COMMAND, run by Tauri on each file with %1 as
      its path, e.g. a signtool or Azure Trusted Signing command line. When the program's path has
      spaces, give it as JSON instead: {"cmd": "C:\\Program Files (x86)\\...\\signtool.exe", "args": [..., "%1"]}.
    - Node, Rust (stable, MSVC), the GitHub CLI signed in.

  Every slow step has a time limit, and the whole run stops after an hour.

.PARAMETER DryRun
  Checks everything and says what it would do, without building or uploading.
#>
param([switch]$DryRun)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
$windows = Split-Path -Parent $PSScriptRoot
Set-Location $windows
$started = Get-Date
$backstop = $started.AddHours(1)
$logs = Join-Path $windows "build\logs"
New-Item -ItemType Directory -Force -Path $logs | Out-Null

function Fail([string]$message) {
  Write-Host $message -ForegroundColor Red
  exit 1
}

# Runs a program with a time limit, its output going to a log file rather than a pipe (a pipe can
# hold a finished step open). A step still running at its limit is stopped with everything it
# started, and the run fails in minutes instead of hanging.
function Invoke-Limited([string]$name, [int]$seconds, [string]$file, [string[]]$arguments) {
  $left = [int]($backstop - (Get-Date)).TotalSeconds
  if ($left -le 0) { Fail "The release has run for an hour and was stopped." }
  $limit = [Math]::Min($seconds, $left)
  $log = Join-Path $logs "$name.log"
  $err = Join-Path $logs "$name.err.log"
  Write-Host "→ $name (limit $limit s)"
  $process = Start-Process -FilePath $file -ArgumentList $arguments -NoNewWindow -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError $err
  if (-not $process.WaitForExit($limit * 1000)) {
    & taskkill /PID $process.Id /T /F | Out-Null
    Get-Content $log, $err -Tail 20 -ErrorAction SilentlyContinue
    Fail "$name didn't finish within $limit seconds and was stopped."
  }
  if ($process.ExitCode -ne 0) {
    Get-Content $log, $err -Tail 40 -ErrorAction SilentlyContinue
    Fail "$name failed (exit $($process.ExitCode)). The whole log is in $log."
  }
}

# Only here: the signing keys live on this PC, and releases never run in CI.
if ($env:CI -or $env:GITHUB_ACTIONS) { Fail "Windows releases are cut on the PC that holds the signing keys, not in CI." }

# The installer has to be built from exactly what the tag names, and the tag has to be on GitHub.
$branch = (git rev-parse --abbrev-ref HEAD).Trim()
if ($branch -ne "release") { Fail "Releases are built from release; this is $branch." }
if (git status --porcelain) { Fail "Commit or stash your changes first; a release is built from a clean tree." }
git fetch --quiet --tags origin release
if ((git rev-parse HEAD).Trim() -ne (git rev-parse origin/release).Trim()) { Fail "release and origin/release differ. Pull first." }
$tag = "$(git describe --exact-match --tags HEAD 2>$null)".Trim()
if ($tag -match '^v(\d+\.\d+\.\d+)$') {
  $version = $Matches[1]
} else {
  Fail "HEAD isn't at a version tag. Run the Mac's scripts/release.sh first, then pull release here."
}
$repo = (gh repo view --json nameWithOwner -q .nameWithOwner).Trim()
gh release view $tag --json tagName 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "There's no GitHub release for $tag yet. The Mac's release publishes it." }

# The updater key: refuse rather than ship copies that can never be updated.
$config = Get-Content "src-tauri\tauri.conf.json" -Raw | ConvertFrom-Json
$pubkey = $config.plugins.updater.pubkey
if (-not $pubkey -or $pubkey -like "REPLACE_*") { Fail "Put the updater's public key in plugins.updater.pubkey in src-tauri\tauri.conf.json first." }
if (-not $env:TAURI_SIGNING_PRIVATE_KEY) { $env:TAURI_SIGNING_PRIVATE_KEY = Join-Path $env:USERPROFILE ".tauri\process-code.key" }
if (-not (Test-Path $env:TAURI_SIGNING_PRIVATE_KEY)) { Fail "The updater's private key isn't at $env:TAURI_SIGNING_PRIVATE_KEY." }
$pubFile = "$($env:TAURI_SIGNING_PRIVATE_KEY).pub"
if ((Test-Path $pubFile) -and ((Get-Content $pubFile -Raw).Trim() -ne $pubkey.Trim())) {
  Fail "The updater key on this PC isn't the one in tauri.conf.json. Installed copies would refuse the update."
}
if (-not $env:PC_SIGN_COMMAND) { Fail "Set PC_SIGN_COMMAND to the Authenticode signing command (with %1 for the file)." }

$asset = "ProcessCode-Setup.exe"
$url = "https://github.com/$repo/releases/download/$tag/$asset"
if ($DryRun) {
  Write-Host "Would build Process Code $version, sign it, and upload $asset and latest.json to $tag ($url)."
  exit 0
}

# Tests first, on the front end and the Rust side (cargo test needs the built front end).
Invoke-Limited "npm-ci" 600 "cmd.exe" @("/d", "/c", "npm ci")
Invoke-Limited "vitest" 300 "cmd.exe" @("/d", "/c", "npm test")
Invoke-Limited "vite-build" 300 "cmd.exe" @("/d", "/c", "npm run build")
Invoke-Limited "cargo-test" 1200 "cmd.exe" @("/d", "/c", "cd src-tauri && cargo test")

# The build, at the tag's version, with the updater's signature and Authenticode.
# PC_SIGN_COMMAND is a command line, or JSON {"cmd": "...", "args": ["...", "%1"]} when the
# program's path has spaces (a plain string is split at every space).
$sign = if ($env:PC_SIGN_COMMAND.TrimStart().StartsWith("{")) { $env:PC_SIGN_COMMAND | ConvertFrom-Json } else { $env:PC_SIGN_COMMAND }
$overrides = @{
  version = $version
  bundle  = @{ createUpdaterArtifacts = $true; windows = @{ signCommand = $sign } }
} | ConvertTo-Json -Depth 6 -Compress
$overridesFile = Join-Path $logs "release-config.json"
Set-Content -Path $overridesFile -Value $overrides -Encoding utf8
Invoke-Limited "tauri-build" 1800 "cmd.exe" @("/d", "/c", "npx tauri build --config `"$overridesFile`"")

$nsis = Join-Path $windows "src-tauri\target\release\bundle\nsis"
$setup = Get-ChildItem $nsis -Filter "*_${version}_*-setup.exe" | Select-Object -First 1
if (-not $setup) { Fail "The build left no installer for $version in $nsis." }
$sig = "$($setup.FullName).sig"
if (-not (Test-Path $sig)) { Fail "The build left no updater signature beside the installer." }
$authenticode = Get-AuthenticodeSignature $setup.FullName
if ($authenticode.Status -ne "Valid") { Fail "The installer's Authenticode signature isn't valid: $($authenticode.StatusMessage)" }

# A fixed name, so the address never changes (GitHub would turn the spaces in Tauri's into dots),
# and the feed installed copies read: https://github.com/<repo>/releases/latest/download/latest.json
$out = Join-Path $windows "build"
Copy-Item $setup.FullName (Join-Path $out $asset) -Force
$notes = (gh release view $tag --json body -q .body)
$feed = [ordered]@{
  version   = $version
  notes     = ($notes -join "`n")
  pub_date  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  platforms = [ordered]@{
    "windows-x86_64" = [ordered]@{ signature = (Get-Content $sig -Raw).Trim(); url = $url }
  }
}
$feedFile = Join-Path $out "latest.json"
$feed | ConvertTo-Json -Depth 5 | Set-Content -Path $feedFile -Encoding utf8

Invoke-Limited "upload" 900 "gh" @("release", "upload", $tag, "`"$(Join-Path $out $asset)`"", "`"$feedFile`"", "--clobber")
$minutes = [int]((Get-Date) - $started).TotalMinutes
Write-Host "Process Code $version for Windows is on $tag ($minutes min)." -ForegroundColor Green
