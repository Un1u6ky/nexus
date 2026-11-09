# Builds the Nexus Display driver package and signs it with this PC's self-signed "Nexus Display Driver" certificate.
# The package lands in src\Nexus.VirtualDisplay\native\NexusDisplay: NexusDisplay.dll, .inf, .cat, .cer and NexusDisplaySetup.exe.
# Needs Visual Studio C++ (v143) and the Windows Driver Kit headers and tools. Nexus.VirtualDisplay.csproj runs it after its build.
#
# An already signed package is left alone until a driver source changes. Relinking every portable publish failed the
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
$cat = Join-Path $package "NexusDisplay.cat"
$cer = Join-Path $package "NexusDisplay.cer"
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
    foreach ($file in @($dll, $inf, $cat, $cer, $setup)) {
        if (-not (Test-Path $file)) { return $false }
    }
    $inputs = @(Get-ChildItem $driver -File | Where-Object { $_.Extension -in ".cpp", ".h", ".def", ".inf", ".vcxproj" })
    if ($inputs.Count -eq 0) { return $false }
    $newestInput = ($inputs | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
    $dllTime = (Get-Item $dll).LastWriteTimeUtc
    $setupTime = (Get-Item $setup).LastWriteTimeUtc
    if ($newestInput -gt $dllTime -or $newestInput -gt $setupTime) { return $false }
    $catalogTime = (Get-Item $cat).LastWriteTimeUtc
    $newestPayload = @($dllTime, $setupTime, (Get-Item $inf).LastWriteTimeUtc) | Sort-Object -Descending | Select-Object -First 1
    return $catalogTime -ge $newestPayload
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
    Write-Host "Nexus Display package is already signed: $package"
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
        Write-Host "Nexus Display package is already signed: $package"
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

    # Stray linker leftovers from older builds. Inf2Cat hashes what the INF lists; a locked leftover must not fail the publish.
    if (Test-Path $package) {
        Get-ChildItem $package -File |
            Where-Object { $_.Extension -in ".lib", ".exp", ".pdb", ".ilk", ".iobj", ".ipdb" } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }

    if (Test-PackageCurrent) {
        Write-Host "Nexus Display package is already signed: $package"
        exit 0
    }

    $bin = Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin") -Directory |
        Where-Object { $_.Name -match '^10\.' -and (Test-Path (Join-Path $_.FullName "x86\Inf2Cat.exe")) } |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    if (-not $bin) { throw "The Windows Driver Kit (Inf2Cat.exe) is missing." }
    $signtool = Join-Path $bin.FullName "x64\signtool.exe"
    $inf2cat = Join-Path $bin.FullName "x86\Inf2Cat.exe"

    # One certificate per build PC, kept in the current user's store. Install trusts its public half on the target PC.
    $subject = "CN=Nexus Display Driver"
    $certificate = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
        Where-Object { $_.Subject -eq $subject -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
    if (-not $certificate) {
        $certificate = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject -CertStoreLocation Cert:\CurrentUser\My `
            -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(10)
    }
    Export-Certificate -Cert $certificate -FilePath $cer -Type CERT | Out-Null

    function Sign([string]$file) {
        Invoke-Native $signtool @("sign", "/q", "/fd", "sha256", "/sha1", $certificate.Thumbprint, "/s", "My", $file) | Out-Null
        if ($script:NativeExit -ne 0) { throw "signtool failed on $file with exit code $($script:NativeExit)" }
    }

    Sign $dll
    Sign $setup
    if (Test-Path $cat) { Remove-Item $cat -Force }
    Invoke-Native $inf2cat @("/driver:$package", "/os:10_VB_X64", "/uselocaltime") | Out-Null
    if ($script:NativeExit -ne 0) { throw "Inf2Cat failed with exit code $($script:NativeExit)" }
    Sign $cat
    Write-Host "Nexus Display package signed with $($certificate.Thumbprint): $package"
}
finally {
    if ($acquired) { [void]$mutex.ReleaseMutex() }
    $mutex.Dispose()
}
