# Builds the Windows Bluetooth HFP helper and, when the Windows SDK tools and a signing certificate are
# available, the sparse MSIX identity package.
#
# The helper uses Windows.ApplicationModel.Calls.PhoneLineTransportDevice / PhoneCall. Those APIs require
# package identity; a sparse package with AllowExternalContent gives identity to NexusPhoneHeadset.exe
# without changing its install folder. The executable carries app.manifest with the matching <msix>
# publisher/packageName/applicationId, so Windows recognizes it when launched from ExternalLocation.
#
#   .\Scripts\build-phone-headset.ps1
#   .\Scripts\build-phone-headset.ps1 -CertificatePath .\nexus-dev.pfx -CertificatePassword secret
#
# A production certificate must have Subject matching the package Publisher (CN=Nexus here) and be trusted
# on the target PC. For local development a self-signed certificate is enough after exporting its public
# .cer and importing it into Cert:\CurrentUser\TrustedPeople. The signed package is written to
# dist\Nexus.PhoneHeadset.msix. Without a certificate the helper and loose manifest are still built; use
# register-phone-headset.ps1 with a signed package or Developer Mode for loose registration.
param(
    [string]$CertificatePath = "",
    [string]$CertificatePassword = "",
    [string]$Configuration = "Release"
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $windows "dist"
$project = Join-Path $windows "src\Nexus.PhoneHeadset.Helper\Nexus.PhoneHeadset.Helper.csproj"
$helperFolder = Join-Path $windows "app\Helpers\PhoneHeadset"
$manifestSource = Join-Path $windows "src\Nexus.PhoneHeadset.Helper\AppxManifest.xml"
$assetsSource = Join-Path $windows "src\Nexus.App\Assets\Nexus.png"
$version = ([xml](Get-Content (Join-Path $windows "Directory.Build.props"))).Project.PropertyGroup.Version | Select-Object -First 1
if (-not $version) { throw "No <Version> in Directory.Build.props." }
# MSIX Identity Version needs four parts; Directory.Build.props carries three.
if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') { $version = "$version.0" }

New-Item -ItemType Directory -Force -Path $helperFolder | Out-Null
$publishStage = Join-Path $dist "build\phone-headset"
if (Test-Path $publishStage) { Remove-Item $publishStage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $publishStage | Out-Null

# Self-contained single file: the portable Nexus carries no shared .NET runtime beside it, and the helper is
# launched directly from its external-location folder.
& dotnet publish $project -c $Configuration -r win-x64 --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=false `
    -p:DebugType=none `
    -p:DebugSymbols=false `
    -p:CopyOutputSymbolsToPublishDirectory=false `
    -p:SatelliteResourceLanguages=en `
    -p:PublishDir="$publishStage\\"
if ($LASTEXITCODE -ne 0) { throw "dotnet publish Nexus.PhoneHeadset.Helper failed with exit code $LASTEXITCODE" }

Copy-Item (Join-Path $publishStage "NexusPhoneHeadset.exe") (Join-Path $helperFolder "NexusPhoneHeadset.exe") -Force
New-Item -ItemType Directory -Force -Path (Join-Path $helperFolder "Assets") | Out-Null
Copy-Item $assetsSource (Join-Path $helperFolder "Assets\Nexus.png") -Force
$manifestText = Get-Content $manifestSource -Raw
$manifestText = [regex]::new('Version="[^"]+"').Replace($manifestText, "Version=`"$version`"", 1)
Set-Content -Path (Join-Path $helperFolder "AppxManifest.xml") -Value $manifestText -Encoding UTF8

# MakeAppx validates a package from a tiny folder containing only the manifest and logo; the exe and all
# other files stay external (AllowExternalContent / /nv).
$stage = Join-Path $dist "phone-headset-package"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path (Join-Path $stage "Assets") | Out-Null
Set-Content -Path (Join-Path $stage "AppxManifest.xml") -Value $manifestText -Encoding UTF8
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
    Write-Host "MakeAppx.exe was not found; the helper is built in $helperFolder but no .msix package was made."
    exit 0
}

New-Item -ItemType Directory -Force -Path $dist | Out-Null
$msix = Join-Path $dist "Nexus.PhoneHeadset.msix"
& $makeAppx pack /o /d $stage /nv /p $msix
if ($LASTEXITCODE -ne 0) { throw "MakeAppx failed with exit code $LASTEXITCODE" }
Remove-Item $stage -Recurse -Force

if (-not $CertificatePath) {
    Write-Host "Built $msix unsigned. Pass -CertificatePath/-CertificatePassword to sign it, or register the loose folder in Developer Mode."
    exit 0
}

if (-not (Test-Path $CertificatePath)) { throw "Certificate not found: $CertificatePath" }
$signTool = Find-SdkTool "SignTool.exe"
if (-not $signTool) { throw "SignTool.exe was not found. Install the Windows SDK to sign the sparse package." }
& $signTool sign /fd SHA256 /f $CertificatePath /p $CertificatePassword $msix
if ($LASTEXITCODE -ne 0) { throw "SignTool failed with exit code $LASTEXITCODE" }
Write-Host "Built signed sparse package: $msix"
