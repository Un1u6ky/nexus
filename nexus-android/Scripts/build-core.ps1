param(
    [Parameter(Mandatory = $true)][string]$Ndk,
    [Parameter(Mandatory = $true)][string]$Repo,
    [Parameter(Mandatory = $true)][string]$Dest
)

$ErrorActionPreference = "Stop"
$cargoBin = Join-Path $env:USERPROFILE ".cargo\bin"
if (Test-Path -LiteralPath $cargoBin) {
    $env:PATH = "$cargoBin;$env:PATH"
}
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    throw "Rust is not installed. Install rustup, then run: rustup target add aarch64-linux-android x86_64-linux-android"
}
if (-not (Test-Path -LiteralPath $Ndk)) {
    throw "Android NDK not found at $Ndk. Install NDK (Side by side) from the Android SDK Manager."
}

$prebuilt = Join-Path $Ndk "toolchains\llvm\prebuilt"
$hostDir = Get-ChildItem -LiteralPath $prebuilt -Directory | Select-Object -First 1
if (-not $hostDir) {
    throw "NDK LLVM prebuilt toolchain not found under $prebuilt"
}
$bin = Join-Path $hostDir.FullName "bin"

function Tool([string]$Name) {
    foreach ($ext in @(".cmd", ".exe", "")) {
        $path = Join-Path $bin ($Name + $ext)
        if (Test-Path -LiteralPath $path) { return $path }
    }
    throw "NDK tool not found: $Name in $bin"
}

$armCc = Tool "aarch64-linux-android26-clang"
$x64Cc = Tool "x86_64-linux-android26-clang"
$ar = Tool "llvm-ar"
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = $armCc
$env:CC_aarch64_linux_android = $armCc
$env:AR_aarch64_linux_android = $ar
$env:CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER = $x64Cc
$env:CC_x86_64_linux_android = $x64Cc
$env:AR_x86_64_linux_android = $ar
$env:CARGO_TARGET_DIR = Join-Path $Repo "target"
$page = "-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-soname,libnexus_ffi.so"
if ($env:RUSTFLAGS) { $env:RUSTFLAGS = "$env:RUSTFLAGS $page" } else { $env:RUSTFLAGS = $page }

if (Get-Command rustup -ErrorAction SilentlyContinue) {
    rustup target add aarch64-linux-android x86_64-linux-android
}

$manifest = Join-Path $Repo "Cargo.toml"
cargo build -p nexus-ffi --release --target aarch64-linux-android --manifest-path $manifest
if ($LASTEXITCODE -ne 0) { throw "cargo failed for aarch64-linux-android" }
cargo build -p nexus-ffi --release --target x86_64-linux-android --manifest-path $manifest
if ($LASTEXITCODE -ne 0) { throw "cargo failed for x86_64-linux-android" }

$armOut = Join-Path $Dest "arm64-v8a"
$x64Out = Join-Path $Dest "x86_64"
New-Item -ItemType Directory -Force -Path $armOut | Out-Null
New-Item -ItemType Directory -Force -Path $x64Out | Out-Null
Copy-Item -LiteralPath (Join-Path $Repo "target\aarch64-linux-android\release\libnexus_ffi.so") -Destination (Join-Path $armOut "libnexus_ffi.so") -Force
Copy-Item -LiteralPath (Join-Path $Repo "target\x86_64-linux-android\release\libnexus_ffi.so") -Destination (Join-Path $x64Out "libnexus_ffi.so") -Force
