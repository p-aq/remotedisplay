# Windows release for Remote Display MC: builds the client (Dart), ensures the engine DLL,
# assembles the portable ZIP and the Inno Setup installer in release/out/, and optionally
# uploads everything to a GitHub Release of the repo (private) with `gh`.
#
# Usage:  powershell -ExecutionPolicy Bypass -File release/release-windows.ps1 [-Tag v0.1.0] [-Upload] [-SkipBuild]
#   -Tag        release tag (default: v<version from client/pubspec.yaml>)
#   -Upload     creates (if it doesn't exist) the GitHub Release and uploads the artifacts
#   -SkipBuild  doesn't rebuild the Flutter client (uses the existing Release)
# Requirements: Flutter 3.24.5 (via fvm: C:\Users\sam\fvm\versions\3.24.5), Inno Setup 6, gh authenticated
# as an account that can publish to the release repo: -Repo, else $env:RD_RELEASE_REPO, else
# p-aq/remotedisplay, the same as release-mac.sh, so one release isn't split across two repos.
# The engine DLL (engine/rustdesk/target/release/librustdesk.dll) is built separately
# (recipe and gotchas in tools/README.md, "Building the Windows CLIENT").
param([string]$Tag = '', [switch]$Upload, [switch]$SkipBuild, [string]$Repo = '')
if (-not $Repo) { $Repo = $env:RD_RELEASE_REPO }
if (-not $Repo) { $Repo = 'p-aq/remotedisplay' }
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path (Split-Path -Parent $PSCommandPath) '..')
$client = Join-Path $root 'client'
$release = Join-Path $client 'build\windows\x64\runner\Release'
$out = Join-Path $root 'release\out'
New-Item -ItemType Directory -Force $out | Out-Null

$version = ((Get-Content (Join-Path $client 'pubspec.yaml') | Select-String '^version:') -replace 'version:\s*', '' -split '\+')[0].Trim()
if (-not $Tag) { $Tag = "v$version" }
Write-Host "Remote Display MC $version  (tag $Tag)"

if (-not $SkipBuild) {
  $env:PATH = "C:\Users\sam\fvm\versions\3.24.5\bin;$env:PATH"
  Push-Location $client
  flutter build windows --release
  if ($LASTEXITCODE -ne 0) { throw 'flutter build failed' }
  Pop-Location
}

# Engine DLL: whichever is newer between cargo's target build and the one already bundled.
$dllSrc = Join-Path $root 'engine\rustdesk\target\release\librustdesk.dll'
$dllDst = Join-Path $release 'librustdesk.dll'
if (Test-Path $dllSrc) {
  if (-not (Test-Path $dllDst) -or (Get-Item $dllSrc).LastWriteTime -gt (Get-Item $dllDst).LastWriteTime) {
    Copy-Item $dllSrc $dllDst -Force; Write-Host 'librustdesk.dll updated from target/release'
  }
}
if (-not (Test-Path $dllDst)) { throw "missing $dllDst (build the engine first)" }

# AGPL: ship the license text and the third-party notices with the binaries
# (they end up in the portable ZIP and, via {#SourceDir}\*, in the installer).
Copy-Item (Join-Path $root 'LICENSE') (Join-Path $release 'LICENSE.txt') -Force
Copy-Item (Join-Path $root 'NOTICE.md') (Join-Path $release 'NOTICE.md') -Force
# Not done for Windows yet (#98, #106): THIRD-PARTY-LICENSES.txt describes the Mac build. The
# Windows engine's FFmpeg is built with --enable-gpl (engine/rustdesk/res/vcpkg/ffmpeg/portfile.cmake),
# so a Windows release must carry the GPL's text and a licence file for the libraries that build links.

# 1) Portable ZIP (the Release folder runs from anywhere, no install needed)
$zip = Join-Path $out "RDMC-$version-windows-x64-portable.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $release '*') -DestinationPath $zip -CompressionLevel Optimal
Write-Host "portable: $zip"

# 2) Inno Setup installer
$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe', 'C:\Program Files\Inno Setup 6\ISCC.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'ISCC.exe not found (winget install JRSoftware.InnoSetup)' }
& $iscc /Q "/DAppVersion=$version" "/DSourceDir=$release" "/DOutDir=$out" (Join-Path $root 'release\windows\remotedisplay.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC failed' }
$setup = Join-Path $out "RDMC-Setup-$version.exe"
Write-Host "installer: $setup"

# 3) GitHub Release (private repo: only collaborators can see it)
if ($Upload) {
  Push-Location $root
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  # The tag goes on the commit this was built from (see release-mac.sh): it has to be pushed.
  $sha = (git rev-parse HEAD).Trim()
  # A tag that already names another commit (inherited from the original): bump the version.
  $tagSha = (gh api "repos/$Repo/commits/$Tag" --jq .sha 2>$null | Out-String).Trim()
  if ($tagSha -match '^[0-9a-f]{40}$' -and $tagSha -ne $sha) { throw "$Tag in $Repo is commit $tagSha, not $sha; bump the version" }
  gh release view $Tag --repo $Repo *> $null; $exists = ($LASTEXITCODE -eq 0)
  $ErrorActionPreference = $prev
  if (-not $exists) {
    gh release create $Tag --repo $Repo --target $sha --title "Remote Display MC $version" --notes "Build $version. Windows: installer + portable. Mac/Android/iOS: see assets." | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'gh release create failed' }
    Write-Host "release $Tag created"
  }
  gh release upload $Tag $zip $setup --repo $Repo --clobber
  if ($LASTEXITCODE -ne 0) { throw 'gh release upload failed' }
  Write-Host "uploaded to GitHub Releases ($Tag)"
  Pop-Location
}
Write-Host 'OK'
