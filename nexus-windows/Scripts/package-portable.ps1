$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $windows
$ffi = Join-Path $repo "target\x86_64-pc-windows-msvc\release\nexus_ffi.dll"
if (-not (Test-Path $ffi)) {
    $ffi = Join-Path $windows "native\nexus_ffi.dll"
}
if (-not (Test-Path $ffi)) {
    throw "nexus_ffi.dll is missing. From the repository root: cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc"
}

# A running Nexus from this checkout holds its files, so the build would warn that they are in use. Close it first.
Get-Process Nexus.App -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($windows, [StringComparison]::OrdinalIgnoreCase) } |
    ForEach-Object {
        Write-Host "Closing Nexus (process $($_.Id)) so the build can replace it."
        Stop-Process -Id $_.Id -Force
        $_.WaitForExit(10000) | Out-Null
    }

$dist = Join-Path $windows "dist"
$menu = Join-Path $dist "context-menu"
if (Test-Path $menu) {
    Remove-Item $menu -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $menu | Out-Null

function Publish-Context([string]$project, [string]$name) {
    & dotnet publish $project -c Release -r win-x64 --self-contained true `
        -p:SelfContained=true `
        -p:PublishSingleFile=false `
        -p:DebugType=none `
        -p:DebugSymbols=false `
        -p:CopyOutputSymbolsToPublishDirectory=false `
        -p:SatelliteResourceLanguages=en `
        -p:OutputPath="$dist\build\$name\\" `
        -p:PublishDir="$menu\\" `
        -p:AppendTargetFrameworkToOutputPath=false `
        -p:AppendRuntimeIdentifierToOutputPath=false `
        -p:AppendPlatformToOutputPath=false
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet publish $name failed with exit code $LASTEXITCODE"
    }
}

Publish-Context (Join-Path $windows "src\Nexus.Shell\Nexus.Shell.csproj") "shell"
Publish-Context (Join-Path $windows "src\Nexus.Menu\Nexus.Menu.csproj") "menu"
foreach ($required in @("Nexus.Shell.comhost.dll", "Nexus.Menu.exe", "hostfxr.dll", "AppxManifest.xml")) {
    if (-not (Test-Path (Join-Path $menu $required))) {
        throw "Context menu publish did not produce $required"
    }
}

$project = Join-Path $windows "src\Nexus.App\Nexus.App.csproj"
# Publish beside the final name. GenerateBundle deletes the destination exe, and a running
# dist\Nexus.App.exe makes that delete fail the whole portable build.
$stage = Join-Path $dist "staging"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
dotnet publish $project -c Release -p:NexusPortable=true -p:PublishDir="$stage\\"
if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed with exit code $LASTEXITCODE"
}

$built = Join-Path $stage "Nexus.App.exe"
if (-not (Test-Path $built)) {
    throw "Publish finished without $built"
}

function Test-Writable([string]$Path) {
    if (-not (Test-Path $Path)) { return $true }
    try {
        $stream = [System.IO.File]::Open($Path, "Open", "ReadWrite", "None")
        $stream.Close()
        return $true
    }
    catch { return $false }
}

$exe = Join-Path $dist "Nexus.App.exe"
$updated = Join-Path $dist "Nexus.App.updated.exe"
if (-not (Test-Writable $exe)) {
    if (-not (Test-Writable $updated)) {
        throw "Nexus.App.exe and Nexus.App.updated.exe are both in use. Close them and run the script again."
    }
    Copy-Item $built $updated -Force
    $exe = $updated
    Write-Host "Nexus.App.exe is running, so it was left in place."
}
else {
    Copy-Item $built $exe -Force
    if (Test-Path $updated) { Remove-Item $updated -Force }
}
Remove-Item $stage -Recurse -Force
Get-ChildItem $dist -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notin @("Nexus.App.exe", "Nexus.App.updated.exe") } |
    Remove-Item -Force

$item = Get-Item $exe
Write-Host ("Send this file: {0} ({1:N1} MB)" -f $item.FullName, ($item.Length / 1MB))
