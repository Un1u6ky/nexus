# Builds the Windows Bluetooth HFP helper and its unsigned sparse MSIX. Nexus signs it when the user installs
# the phone headset in Drivers and plug-ins.
#
# The helper uses Windows.ApplicationModel.Calls.PhoneLineTransportDevice / PhoneCall. Those APIs require
# package identity; a sparse package with AllowExternalContent gives identity to NexusPhoneHeadset.exe
# without changing its install folder. The executable carries app.manifest with the matching <msix>
# publisher/packageName/applicationId, so Windows recognizes it when launched from ExternalLocation.
#
#   .\Scripts\build-phone-headset.ps1
param(
    [string]$Configuration = "Release",
    [string]$HelperFolder = ""
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $windows "dist"
$project = Join-Path $windows "src\Nexus.PhoneHeadset.Helper\Nexus.PhoneHeadset.Helper.csproj"
if (-not $HelperFolder) { $HelperFolder = Join-Path $windows "app\Helpers\PhoneHeadset" }
$manifestSource = Join-Path $windows "src\Nexus.PhoneHeadset.Helper\AppxManifest.xml"
$assetsSource = Join-Path $windows "src\Nexus.App\Assets\Nexus.png"

New-Item -ItemType Directory -Force -Path $helperFolder | Out-Null
$bundledPackage = Join-Path $helperFolder "Nexus.PhoneHeadset.msix"
if (Test-Path $bundledPackage) { Remove-Item $bundledPackage -Force }
$publishStage = Join-Path $dist "build\phone-headset"
if (Test-Path $publishStage) { Remove-Item $publishStage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $publishStage | Out-Null

# Self-contained single file: the portable Nexus carries no shared .NET runtime beside it, and the helper is
# launched directly from its external-location folder.
& dotnet publish $project -c $Configuration -r win-x64 --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:DebugType=none `
    -p:DebugSymbols=false `
    -p:CopyOutputSymbolsToPublishDirectory=false `
    -p:SatelliteResourceLanguages=en `
    -p:OutputPath="$dist\build\phone-headset-bin\\" `
    -p:PublishDir="$publishStage\\"
if ($LASTEXITCODE -ne 0) { throw "dotnet publish Nexus.PhoneHeadset.Helper failed with exit code $LASTEXITCODE" }

Copy-Item (Join-Path $publishStage "NexusPhoneHeadset.exe") (Join-Path $helperFolder "NexusPhoneHeadset.exe") -Force
New-Item -ItemType Directory -Force -Path (Join-Path $helperFolder "Assets") | Out-Null
Copy-Item $assetsSource (Join-Path $helperFolder "Assets\Nexus.png") -Force
Copy-Item $manifestSource (Join-Path $helperFolder "AppxManifest.xml") -Force

# MakeAppx validates a package from a tiny folder containing only the manifest and logo; the exe and all
# other files stay external (AllowExternalContent / /nv).
$stage = Join-Path $dist "phone-headset-package"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path (Join-Path $stage "Assets") | Out-Null
Copy-Item $manifestSource (Join-Path $stage "AppxManifest.xml")
Copy-Item $assetsSource (Join-Path $stage "Assets\Nexus.png") -Force

function Find-SdkTool([string]$name) {
    $onPath = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    if ($onPath) { return $onPath }
    $kits = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin",
        "$env:ProgramFiles\Windows Kits\10\bin"
    ) | Where-Object { $_ -and (Test-Path $_) }
    foreach ($root in $kits) {
        $found = Get-ChildItem $root -Recurse -Filter $name -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

$makeAppx = Find-SdkTool "MakeAppx.exe"
if (-not $makeAppx) {
    throw "MakeAppx.exe was not found. Install the Windows SDK to build the phone headset package."
}

New-Item -ItemType Directory -Force -Path $dist | Out-Null
$msix = Join-Path $dist "Nexus.PhoneHeadset.msix"
& $makeAppx pack /o /d $stage /nv /p $msix
if ($LASTEXITCODE -ne 0) { throw "MakeAppx failed with exit code $LASTEXITCODE" }
Remove-Item $stage -Recurse -Force

Copy-Item $msix $bundledPackage -Force
Write-Host "Built sparse package for local installation: $msix"
