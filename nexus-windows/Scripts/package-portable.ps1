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
dotnet publish $project -c Release -p:NexusPortable=true
if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed with exit code $LASTEXITCODE"
}

$dist = Join-Path $windows "dist"
Get-ChildItem $dist -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "Nexus.App.exe" } | Remove-Item -Force
$exe = Join-Path $dist "Nexus.App.exe"
if (-not (Test-Path $exe)) {
    throw "Publish finished without $exe"
}

$item = Get-Item $exe
Write-Host ("Send this file: {0} ({1:N1} MB)" -f $item.FullName, ($item.Length / 1MB))
