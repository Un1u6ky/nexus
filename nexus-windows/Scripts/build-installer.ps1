# Builds the Nexus installer, dist\Nexus-<version>-Setup.exe, with Inno Setup 6 from installer\Nexus.iss.
# It first builds the portable dist\Nexus-<version>-Portable.exe with package-portable.ps1 and packs that file
# (installed as Nexus.App.exe); -NoBuild packs the one already there. Inno Setup: winget install JRSoftware.InnoSetup (or https://jrsoftware.org/isdl.php).
# The installer is not signed, so SmartScreen asks once on another PC, as it does for the portable exe.
param(
    [switch]$NoBuild
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $windows "dist"

$iscc = @(
    (Get-Command ISCC.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source),
    (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $iscc) {
    throw "Inno Setup 6 is missing. Install it with: winget install JRSoftware.InnoSetup"
}

$version = ([xml](Get-Content (Join-Path $windows "Directory.Build.props"))).Project.PropertyGroup.Version | Select-Object -First 1
if (-not $version) {
    throw "No <Version> in Directory.Build.props."
}

if (-not $NoBuild) {
    & (Join-Path $PSScriptRoot "package-portable.ps1")
}

# package-portable.ps1 writes the .updated.exe when the portable file is running; take the newer one.
$exe = @("Nexus-$version-Portable.updated.exe", "Nexus-$version-Portable.exe") |
    ForEach-Object { Join-Path $dist $_ } |
    Where-Object { Test-Path $_ } |
    Sort-Object { (Get-Item $_).LastWriteTimeUtc } -Descending |
    Select-Object -First 1
if (-not $exe) {
    throw "dist\Nexus-$version-Portable.exe is missing. Run the script without -NoBuild, or Scripts\package-portable.ps1 first."
}

$output = $dist
# Right after the portable build an antivirus may still hold the folder, and Inno Setup then fails to write
# the setup's resources ("EndUpdateResource failed"). A second try a few seconds later goes through.
for ($try = 1; ; $try++) {
    & $iscc /Q "/DVersion=$version" "/DAppExe=$exe" "/DOutputDir=$output" (Join-Path $windows "installer\Nexus.iss")
    if ($LASTEXITCODE -eq 0) { break }
    if ($try -ge 3) {
        throw "Inno Setup failed with exit code $LASTEXITCODE"
    }
    Write-Host "Inno Setup failed (exit code $LASTEXITCODE); trying again."
    Start-Sleep -Seconds 5
}

$setup = Get-Item (Join-Path $output "Nexus-$version-Setup.exe")
Write-Host ("Send this file: {0} ({1:N1} MB)" -f $setup.FullName, ($setup.Length / 1MB))
