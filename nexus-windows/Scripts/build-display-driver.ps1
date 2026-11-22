# Builds the Nexus Display driver package: NexusDisplay.dll, NexusDisplay.inf and NexusDisplaySetup.exe, in
# src\Nexus.VirtualDisplay\native\NexusDisplay. It is not signed here and carries no certificate: NexusDisplaySetup
# signs it on the PC it installs on, with a certificate made there whose private key it deletes at once. A build
# computer's own key therefore never becomes trusted on anyone else's PC.
# Needs Visual Studio C++ (v143) and the Windows Driver Kit headers. Nexus.VirtualDisplay.csproj runs it after its build.
#
# An already built package is left alone until a driver source changes. Relinking every portable publish failed the
# build whenever the dll, the import library, or the pdb was briefly in use, and MSBuild only reported exit code 1.
$ErrorActionPreference = "Stop"
# MSBuild redirects stderr. PowerShell would otherwise turn a native stderr line into a terminating error.
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

trap {
    Write-Host ($_ | Out-String)
    exit 1
}

$windows = Split-Path -Parent $PSScriptRoot
$driver = Join-Path $windows "src\Nexus.VirtualDisplay\Driver"
$package = Join-Path $windows "src\Nexus.VirtualDisplay\native\NexusDisplay"
$dll = Join-Path $package "NexusDisplay.dll"
$inf = Join-Path $package "NexusDisplay.inf"
# Left by older builds that signed the package here. They must not ship.
$stale = @((Join-Path $package "NexusDisplay.cat"), (Join-Path $package "NexusDisplay.cer"))
$setup = Join-Path $package "NexusDisplaySetup.exe"

function Invoke-Native([string]$File, [string[]]$ArgumentList, [switch]$Quiet) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $script:NativeExit = 0
        $output = @(& $File @ArgumentList 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { "$_" }
        })
        $script:NativeExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if (-not $Quiet) {
        foreach ($line in $output) {
            if ($line) { Write-Host $line }
        }
    }
    return $output
}

function Test-PackageCurrent {
    foreach ($file in @($dll, $inf, $setup)) {
        if (-not (Test-Path $file)) { return $false }
    }
    foreach ($file in $stale) {
        if (Test-Path $file) { return $false }
    }
    $inputs = @(Get-ChildItem $driver -File | Where-Object { $_.Extension -in ".cpp", ".h", ".def", ".inf", ".vcxproj" })
    if ($inputs.Count -eq 0) { return $false }
    $newestInput = ($inputs | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
    $dllTime = (Get-Item $dll).LastWriteTimeUtc
    $setupTime = (Get-Item $setup).LastWriteTimeUtc
    return -not ($newestInput -gt $dllTime -or $newestInput -gt $setupTime)
}

function Test-Writable([string]$Path) {
    if (-not (Test-Path $Path)) { return $true }
    try {
        $stream = [System.IO.File]::Open($Path, "Open", "ReadWrite", "None")
        $stream.Close()
        return $true
    }
    catch {
        return $false
    }
}

if (Test-PackageCurrent) {
    Write-Host "Nexus Display package is already built: $package"
    exit 0
}

foreach ($locked in @($dll, $setup)) {
    if (-not (Test-Writable $locked)) {
        throw "$locked is in use. Close the program that has it open and build again."
    }
}

$mutex = New-Object System.Threading.Mutex($false, "Local\NexusDisplayDriverBuild")
$acquired = $false
try {
    try { $acquired = $mutex.WaitOne([TimeSpan]::FromMinutes(5)) }
    catch [System.Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { throw "Timed out waiting for another Nexus Display driver build." }

    if (Test-PackageCurrent) {
        Write-Host "Nexus Display package is already built: $package"
        exit 0
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    $found = @(Invoke-Native $vswhere @(
            "-latest", "-products", "*", "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "-find", "MSBuild\**\Bin\MSBuild.exe") -Quiet)
    $msbuild = $found | Where-Object { $_ -like "*\MSBuild.exe" } | Select-Object -First 1
    if (-not $msbuild) { throw "Visual Studio with C++ tools is missing." }

    # /nodeReuse:false so the nested MSBuild process does not keep the new dll open after it exits.
    foreach ($project in @("NexusDisplay.vcxproj", "NexusDisplaySetup.vcxproj")) {
        Invoke-Native $msbuild @(
            (Join-Path $driver $project), "/nologo", "/v:m", "/nodeReuse:false",
            "/p:Configuration=Release", "/p:Platform=x64", "/p:ResolveNuGetPackages=false") | Out-Null
        if ($script:NativeExit -ne 0) { throw "$project failed with exit code $($script:NativeExit)" }
    }

    # Stray linker leftovers from older builds, and the catalog and certificate of builds that signed here.
    if (Test-Path $package) {
        Get-ChildItem $package -File |
            Where-Object { $_.Extension -in ".lib", ".exp", ".pdb", ".ilk", ".iobj", ".ipdb" } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
    foreach ($file in $stale) {
        if (Test-Path $file) { Remove-Item $file -Force }
    }
    Write-Host "Nexus Display package built, unsigned (NexusDisplaySetup signs it on the PC it installs on): $package"
}
finally {
    if ($acquired) { [void]$mutex.ReleaseMutex() }
    $mutex.Dispose()
}
