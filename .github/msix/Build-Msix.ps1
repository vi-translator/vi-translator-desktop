# Packs the Windows executables into the Microsoft Store package: one .msix per architecture and
# a .msixbundle of them, for Partner Center (the Store signs it; this file is not installable as it is).
#   ./Build-Msix.ps1 -Version 2.1.0 -Exe @{ x64 = 'path\vi-translator-windows-x64.exe'; arm64 = '...' } -Out out
# Identity from Partner Center (Product management > Product identity), as the repository's variables
# MSIX_IDENTITY_NAME, MSIX_PUBLISHER, MSIX_PUBLISHER_DISPLAY_NAME (or the parameters).
param(
  [Parameter(Mandatory)] [string] $Version,
  [Parameter(Mandatory)] [hashtable] $Exe,
  [Parameter(Mandatory)] [string] $Out,
  [string] $IdentityName = $env:MSIX_IDENTITY_NAME,
  [string] $Publisher = $env:MSIX_PUBLISHER,
  [string] $PublisherDisplayName = $env:MSIX_PUBLISHER_DISPLAY_NAME,
  [string] $Icon = "$PSScriptRoot/../../src-tauri/icons/icon.png"
)
$ErrorActionPreference = 'Stop'
if (-not $IdentityName -or -not $Publisher -or -not $PublisherDisplayName) {
  throw 'The package identity is missing: MSIX_IDENTITY_NAME, MSIX_PUBLISHER and MSIX_PUBLISHER_DISPLAY_NAME (Partner Center, Product identity)'
}
# the Store's version: four parts, the last one 0
$v = [version]$Version
$msixVersion = "$($v.Major).$($v.Minor).$($v.Build).0"

$sdk = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\makeappx.exe" | Sort-Object FullName | Select-Object -Last 1
if (-not $sdk) { throw 'makeappx.exe not found (Windows SDK)' }
$makeappx = $sdk.FullName

New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$work = Join-Path $Out 'msix-work'
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue

# the tiles, from the app's icon (transparent padding where Windows wants it)
Add-Type -AssemblyName System.Drawing
function Save-Tile([string] $path, [int] $w, [int] $h, [double] $scale) {
  $src = [System.Drawing.Image]::FromFile((Resolve-Path $Icon).Path)
  try {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.Clear([System.Drawing.Color]::Transparent)
    $side = [int]([math]::Min($w, $h) * $scale)
    $g.DrawImage($src, [int](($w - $side) / 2), [int](($h - $side) / 2), $side, $side)
    $g.Dispose(); $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  } finally { $src.Dispose() }
}

$packages = Join-Path $Out 'msix-packages'
New-Item -ItemType Directory -Force $packages | Out-Null
foreach ($arch in $Exe.Keys) {
  $dir = Join-Path $work $arch
  $assets = Join-Path $dir 'Assets'
  New-Item -ItemType Directory -Force $assets | Out-Null
  Copy-Item $Exe[$arch] (Join-Path $dir 'vi-translator.exe')
  Save-Tile (Join-Path $assets 'StoreLogo.png') 50 50 1.0
  Save-Tile (Join-Path $assets 'Square44x44Logo.png') 44 44 1.0
  Save-Tile (Join-Path $assets 'Square44x44Logo.targetsize-256_altform-unplated.png') 256 256 1.0
  Save-Tile (Join-Path $assets 'Square150x150Logo.png') 150 150 0.66
  Save-Tile (Join-Path $assets 'Wide310x150Logo.png') 310 150 0.66
  $manifest = (Get-Content "$PSScriptRoot/AppxManifest.xml" -Raw).
    Replace('{IDENTITY_NAME}', [Security.SecurityElement]::Escape($IdentityName)).
    Replace('{PUBLISHER_DISPLAY_NAME}', [Security.SecurityElement]::Escape($PublisherDisplayName)).
    Replace('{PUBLISHER}', [Security.SecurityElement]::Escape($Publisher)).
    Replace('{VERSION}', $msixVersion).
    Replace('{ARCH}', $arch)
  Set-Content (Join-Path $dir 'AppxManifest.xml') $manifest -Encoding utf8
  $msix = Join-Path $packages "vi-translator-$Version-$arch.msix"
  & $makeappx pack /o /d $dir /p $msix
  if ($LASTEXITCODE) { throw "makeappx pack ($arch) failed" }
}
$bundle = Join-Path $Out "vi-translator-$Version.msixbundle"
& $makeappx bundle /o /bv $msixVersion /d $packages /p $bundle
if ($LASTEXITCODE) { throw 'makeappx bundle failed' }
Remove-Item -Recurse -Force $work
Write-Host "Store package: $bundle"
