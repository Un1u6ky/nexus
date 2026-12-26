# Registers the Nexus.PhoneHeadset sparse package for the current user. The package contains only identity
# metadata; NexusPhoneHeadset.exe remains an external file in -Folder (default ..\app\Helpers\PhoneHeadset).
# Its app.manifest carries the same Publisher/Name/ApplicationId, so Windows grants it package identity.
#
# Prefer a signed package built by build-phone-headset.ps1:
#   .\Scripts\register-phone-headset.ps1 -Folder .\app\Helpers\PhoneHeadset -Package .\dist\Nexus.PhoneHeadset.msix
#
# Without -Package this uses Add-AppxPackage -Register on AppxManifest.xml, which is convenient in Developer
# Mode and matches how the contextual menu package is registered. For a self-signed certificate, export the
# public .cer and import it into Cert:\CurrentUser\TrustedPeople before registering the signed package.
param(
    [string]$Folder = "",
    [string]$Package = ""
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
if (-not $Folder) { $Folder = Join-Path $windows "app\Helpers\PhoneHeadset" }
if (-not (Test-Path (Join-Path $Folder "NexusPhoneHeadset.exe"))) {
    throw "NexusPhoneHeadset.exe is missing in $Folder. Run Scripts\build-phone-headset.ps1 first."
}
if (-not (Test-Path (Join-Path $Folder "AppxManifest.xml"))) {
    throw "AppxManifest.xml is missing in $Folder. Run Scripts\build-phone-headset.ps1 first."
}
$Folder = (Resolve-Path $Folder).Path
$existing = Get-AppxPackage -Name "Nexus.PhoneHeadset" -ErrorAction SilentlyContinue
if ($existing) {
    Remove-AppxPackage -Package $existing.PackageFullName
}
try {
    if ($Package) {
        if (-not (Test-Path $Package)) { throw "Package not found: $Package" }
        Add-AppxPackage -Path (Resolve-Path $Package).Path -ExternalLocation $Folder -ForceUpdateFromAnyVersion
    }
    else {
        Add-AppxPackage -Register -Path (Join-Path $Folder "AppxManifest.xml") -ExternalLocation $Folder -ForceUpdateFromAnyVersion
    }
}
catch {
    throw "Could not register Nexus.PhoneHeadset: $($_.Exception.Message)`nBuild a signed package with build-phone-headset.ps1 and pass -Package, or enable Developer Mode for loose registration."
}
Write-Host "Registered Nexus.PhoneHeadset from $Folder"
