# Removes the Nexus.PhoneHeadset sparse package for the current user. Call Nexus Settings to turn the
# headset setting off first, or quit Nexus so the helper disconnects and returns an active call to the phone.
# The helper files under app\Helpers\PhoneHeadset stay; the installer or build script owns them.
$ErrorActionPreference = "Stop"
$packages = Get-AppxPackage -Name "Nexus.PhoneHeadset" -ErrorAction SilentlyContinue
if (-not $packages) {
    Write-Host "Nexus.PhoneHeadset is not registered."
    exit 0
}
foreach ($package in $packages) {
    Remove-AppxPackage -Package $package.PackageFullName
}
Write-Host "Removed Nexus.PhoneHeadset."
