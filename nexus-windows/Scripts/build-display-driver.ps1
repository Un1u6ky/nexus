# Builds the Nexus Display driver package and signs it with this PC's self-signed "Nexus Display Driver" certificate.
# The package lands in src\Nexus.VirtualDisplay\native\NexusDisplay: NexusDisplay.dll, .inf, .cat, .cer and NexusDisplaySetup.exe.
# Needs Visual Studio C++ (v143) and the Windows Driver Kit headers and tools. Nexus.VirtualDisplay.csproj runs it after its build.
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$driver = Join-Path $windows "src\Nexus.VirtualDisplay\Driver"
$package = Join-Path $windows "src\Nexus.VirtualDisplay\native\NexusDisplay"

$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$msbuild = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
if (-not $msbuild) {
    throw "Visual Studio with C++ tools is missing."
}

foreach ($project in @("NexusDisplay.vcxproj", "NexusDisplaySetup.vcxproj")) {
    & $msbuild (Join-Path $driver $project) /nologo /v:m /p:Configuration=Release /p:Platform=x64 /p:ResolveNuGetPackages=false
    if ($LASTEXITCODE -ne 0) {
        throw "$project failed with exit code $LASTEXITCODE"
    }
}

# Only the files the package needs. Inf2Cat hashes what the INF lists.
Get-ChildItem $package -File | Where-Object { $_.Extension -in ".lib", ".exp", ".pdb", ".ilk", ".iobj", ".ipdb" } | Remove-Item -Force

$dll = Join-Path $package "NexusDisplay.dll"
$inf = Join-Path $package "NexusDisplay.inf"
$cat = Join-Path $package "NexusDisplay.cat"
$cer = Join-Path $package "NexusDisplay.cer"
$setup = Join-Path $package "NexusDisplaySetup.exe"
if ((Test-Path $cat) -and (Test-Path $cer)) {
    $catalogTime = (Get-Item $cat).LastWriteTimeUtc
    $newest = @($dll, $inf, $setup | ForEach-Object { (Get-Item $_).LastWriteTimeUtc }) | Sort-Object -Descending | Select-Object -First 1
    if ($catalogTime -ge $newest) {
        Write-Host "Nexus Display package is already signed: $package"
        return
    }
}

$bin = Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin") -Directory |
    Where-Object { $_.Name -match '^10\.' -and (Test-Path (Join-Path $_.FullName "x86\Inf2Cat.exe")) } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (-not $bin) {
    throw "The Windows Driver Kit (Inf2Cat.exe) is missing."
}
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
    & $signtool sign /q /fd sha256 /sha1 $certificate.Thumbprint /s My $file
    if ($LASTEXITCODE -ne 0) {
        throw "signtool failed on $file with exit code $LASTEXITCODE"
    }
}

Sign $dll
Sign $setup
if (Test-Path $cat) {
    Remove-Item $cat -Force
}
& $inf2cat /driver:$package /os:10_VB_X64 /uselocaltime
if ($LASTEXITCODE -ne 0) {
    throw "Inf2Cat failed with exit code $LASTEXITCODE"
}
Sign $cat
Write-Host "Nexus Display package signed with $($certificate.Thumbprint): $package"
