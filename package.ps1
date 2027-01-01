param(
    [string]$Version = "1.0.0"
)

$ErrorActionPreference = "Stop"
# Compress-Archive reads the global preference in Windows PowerShell 5.1 and
# can throw Win32 console errors in non-interactive shells when drawing progress bars.
$global:ProgressPreference = "SilentlyContinue"

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$DistDir  = Join-Path $RepoRoot "dist"
$StageDir = Join-Path $DistDir "stage"
$ModDest  = Join-Path $StageDir "ue4ss\Mods\RV_Expanded"
$ZipPath  = Join-Path $DistDir ("RV_Expanded-v" + $Version.TrimStart("v") + ".zip")

if (Test-Path $StageDir) { Remove-Item $StageDir -Recurse -Force }
if (Test-Path $ZipPath)  { Remove-Item $ZipPath -Force }

New-Item -ItemType Directory -Path $ModDest -Force | Out-Null

Copy-Item -Path (Join-Path $RepoRoot "RV_Expanded\enabled.txt") -Destination $ModDest
Copy-Item -Path (Join-Path $RepoRoot "RV_Expanded\config.lua")  -Destination $ModDest
Copy-Item -Path (Join-Path $RepoRoot "RV_Expanded\Scripts")     -Destination $ModDest -Recurse
Copy-Item -Path (Join-Path $RepoRoot "README.md")               -Destination $ModDest
Copy-Item -Path (Join-Path $RepoRoot "LICENSE")                 -Destination $ModDest

Compress-Archive -Path (Join-Path $StageDir "ue4ss") -DestinationPath $ZipPath -Force
Remove-Item $StageDir -Recurse -Force

Write-Host "Built release archive: $ZipPath"
