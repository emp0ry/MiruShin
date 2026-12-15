[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$SourceZip,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$Sha256,
  [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { throw 'Install Visual Studio 2022 Desktop development with C++.' }
$vs = & $vswhere -latest -products '*' -version '[17.0,18.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 Microsoft.VisualStudio.Component.VC.CMake.Project -property installationPath
if (-not $vs) { throw 'Visual Studio 2022 needs MSVC x64 and the C++ CMake tools.' }
$kits = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10
$sdk = Get-ChildItem (Join-Path $kits 'Include') -Directory | Where-Object {
  $_.Name -match '^10\.0\.\d+\.\d+$' -and [version]$_.Name -ge [version]'10.0.19041.0' -and
  (Test-Path (Join-Path $_.FullName 'um\Windows.h')) -and
  (Test-Path (Join-Path $kits "Lib\$($_.Name)\um\x64\kernel32.lib"))
} | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (-not $sdk) { throw 'Windows SDK 10.0.19041.0 or newer with x64 libraries required.' }
$env:PATH = "$vs\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin;$env:PATH"
if (-not (Get-Command 7z -ErrorAction SilentlyContinue) -and -not (Test-Path "$env:ProgramFiles\7-Zip\7z.exe")) { throw 'Install 7-Zip.' }
Write-Host "Visual Studio 2022 and Windows SDK $($sdk.Name)"
& python "$PSScriptRoot\private_desktop.py" $SourceZip $Sha256 $Output
if ($LASTEXITCODE -ne 0) { throw "Build failed ($LASTEXITCODE). Check the first failed command." }
