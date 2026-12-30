#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(cd .. && pwd)"
ICONS="$ROOT/assets/macos"

OUT="App"
UNIVERSAL="$(pwd)/build/universal"
mkdir -p "$UNIVERSAL"
export NEXUS_FFI_ARCHIVE="$UNIVERSAL/libnexus_ffi.a"
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo build --manifest-path "$ROOT/Cargo.toml" -p nexus-ffi --release --target "$target"
done
lipo -create "$ROOT/target/aarch64-apple-darwin/release/libnexus_ffi.a" \
    "$ROOT/target/x86_64-apple-darwin/release/libnexus_ffi.a" -output "$NEXUS_FFI_ARCHIVE"

# Only the app: the test programs use @testable and build in debug (swift run).
APP_SLICES=()
HEADSET_SLICES=()
# SwiftPM records the deployment target as the build SDK (14.0), which makes macOS
# fall back to the old control and toolbar appearance. Link with the real SDK version,
# as the release runner does, so local builds match the published app.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
PLATFORM_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION")
for arch in arm64 x86_64; do
    # Some SwiftPM versions use the same product path for every architecture.
    build_args=(--scratch-path ".build/universal/$arch" -c release --arch "$arch")
    bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
    # SwiftPM does not track the archive passed as a linker flag.
    rm -f "$bin_dir/Nexus"
    swift build "${build_args[@]}" "${PLATFORM_FLAGS[@]}" --product Nexus
    APP_SLICES+=("$bin_dir/Nexus")
    swift build "${build_args[@]}" "${PLATFORM_FLAGS[@]}" --product NexusHeadset
    HEADSET_SLICES+=("$bin_dir/NexusHeadset")
done
APP="$OUT/Nexus.app"
# A running Nexus keeps the old binary open; replacing the bundle under it leaves the old window running.
# It quits first, and the new bundle is opened by hand afterwards.
if pgrep -x Nexus >/dev/null 2>&1; then
    osascript -e 'tell application id "local.nexus.macos" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
        pgrep -x Nexus >/dev/null 2>&1 || break
        sleep 0.5
    done
    pkill -x Nexus >/dev/null 2>&1 || true
    echo "Quit the running Nexus."
fi
# The app installs an agent that removes Nexus Microphone once the bundle is gone. Deleting the bundle
# below would start it in the middle of this install, so it stays off until the new app starts it again.
launchctl bootout "gui/$(id -u)/local.nexus.macos.remove-microphone" >/dev/null 2>&1 || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${APP_SLICES[@]}" -output "$APP/Contents/MacOS/Nexus"
mkdir -p "$APP/Contents/Helpers"
lipo -create "${HEADSET_SLICES[@]}" -output "$APP/Contents/Helpers/NexusHeadset"
cp App/Info.plist "$APP/Contents/Info.plist"
cp "$ICONS/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICONS/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
rm -rf "$APP/Contents/Resources/ru.lproj"
cp -R App/ru.lproj "$APP/Contents/Resources/ru.lproj"
cat features/calls/HeadsetInfo.ru.strings >> "$APP/Contents/Resources/ru.lproj/InfoPlist.strings"
mkdir -p "$APP/Contents/Resources/en.lproj"
chmod +x "$APP/Contents/MacOS/Nexus"

SYNC="$APP/Contents/PlugIns/NexusFinderSync.appex/Contents"
mkdir -p "$SYNC/MacOS"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
build_swift_extension() {
    local name="$1" output="$2" arch
    shift 2
    for arch in arm64 x86_64; do
        swiftc -parse-as-library -module-name "$name" -O -swift-version 5 \
            -sdk "$SDK" -target "$arch-apple-macosx14.0" -o "$UNIVERSAL/$name-$arch" "$@"
    done
    lipo -create "$UNIVERSAL/$name-arm64" "$UNIVERSAL/$name-x86_64" -output "$output"
}
# The signature macOS ties permissions to. In order: NEXUS_SIGN_IDENTITY, the "Nexus Release" identity from
# Scripts/make-signing-identity.sh (the same in every release, so an update keeps Accessibility and Screen Recording;
# the keychain still asks once for the device key), an Apple Development identity, and ad-hoc as the last resort.
IDENTITIES="$(security find-identity -v -p codesigning)"
SIGN="${NEXUS_SIGN_IDENTITY:-}"
if [ -z "$SIGN" ] && echo "$IDENTITIES" | grep -q '"Nexus Release"'; then
    SIGN="Nexus Release"
fi
if [ -z "$SIGN" ]; then
    SIGN="$(echo "$IDENTITIES" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
fi
if [ -z "$SIGN" ]; then
    SIGN="-"
    echo "Signing ad-hoc: each build is a new app to macOS. Run Scripts/make-signing-identity.sh once to keep one signature." >&2
fi
echo "Signing with: $SIGN"
codesign --force --sign "$SIGN" "$APP/Contents/Helpers/NexusHeadset"
build_swift_extension NexusFinderSync "$SYNC/MacOS/NexusFinderSync" \
    -framework AppKit -framework FinderSync \
    -Xlinker -bundle \
    features/file-transfer/finder-sync/FinderSync.swift
cp features/file-transfer/finder-sync/Info.plist "$SYNC/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/FinderSync.entitlements "$APP/Contents/PlugIns/NexusFinderSync.appex"

CAM="$APP/Contents/Library/SystemExtensions/NexusCamera.appex/Contents"
mkdir -p "$CAM/MacOS"
build_swift_extension NexusCamera "$CAM/MacOS/NexusCamera" \
    -framework Foundation -framework CoreMedia -framework CoreMediaIO -framework CoreVideo \
    -Xlinker -e -Xlinker _NSExtensionMain \
    features/remote-camera/camera-extension/CameraExtension.swift
cp features/remote-camera/camera-extension/Info.plist "$CAM/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/CameraExtension.entitlements "$APP/Contents/Library/SystemExtensions/NexusCamera.appex"

MIC_SYSTEM="/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
MIC_HOME="$HOME/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
MIC_SOURCE="features/remote-audio/microphone-driver"
# A release version alone does not change the driver. Keep the rest of the plist and the signer in the hash.
microphone_hash() {
    {
        cat "$MIC_SOURCE/NexusMicrophone.c"
        awk -v version="$1" -v build="$2" '
            /<key>CFBundleShortVersionString<\/key>/ { print; getline; sub(/>[^<]*</, ">" version "<") }
            /<key>CFBundleVersion<\/key>/ { print; getline; sub(/>[^<]*</, ">" build "<") }
            { print }
        ' "$MIC_SOURCE/Info.plist"
        printf '%s' "$SIGN"
    } | shasum -a 256 | cut -d' ' -f1
}
MIC_HASH="$(microphone_hash "" "")"
MIC_BUNDLED="$APP/Contents/Resources/NexusMicrophone.driver"
MIC="$MIC_BUNDLED/Contents"
mkdir -p "$MIC/MacOS" "$MIC/Resources"
clang -bundle -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -framework CoreAudio -framework CoreFoundation \
    -o "$MIC/MacOS/NexusMicrophone" \
    "$MIC_SOURCE/NexusMicrophone.c"
cp "$MIC_SOURCE/Info.plist" "$MIC/Info.plist"
: > "$MIC/Resources/nexus-microphone"
: > "$MIC/Resources/nexus-microphone-live"
chmod 640 "$MIC/Resources/nexus-microphone" "$MIC/Resources/nexus-microphone-live"
printf '%s\n' "$MIC_HASH" > "$MIC/Resources/source-hash"
# Versions 1.0 through 1.2 hashed their release versions too. Recompute those hashes with the current
# code, other plist fields and signer, so an older installation only matches an equivalent driver.
{
    microphone_hash 1.0 1
    microphone_hash 1.1 2
    microphone_hash 1.2 3
} > "$MIC/Resources/compatible-source-hashes"
# Signed here as the user. Root cannot use a keychain identity, and copying keeps the signature.
codesign --force --sign "$SIGN" "$MIC_BUNDLED"

# This Mac gets the driver right away. Replacing it restarts coreaudiod. Doing that on every build, while Nexus
# still has the driver's shared files open, could leave coreaudiod spinning and every audio device stuck.
# The driver is replaced only when its source or signing identity changed.
# NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh replaces it anyway. NEXUS_MIC_INSTALL=0 leaves it alone, so the
# Remote audio page installs it as it would on a Mac that downloaded Nexus.
if [ -d "$MIC_SYSTEM" ]; then
    MIC_INSTALLED="$MIC_SYSTEM"
else
    MIC_INSTALLED="$MIC_HOME"
fi
MIC_CURRENT="$(cat "$MIC_INSTALLED/Contents/Resources/source-hash" 2>/dev/null || true)"
if [ "${NEXUS_MIC_INSTALL:-1}" = "0" ]; then
    echo "NEXUS_MIC_INSTALL=0: left Nexus Microphone in $MIC_INSTALLED as it is. The Remote audio page installs the one in the app."
elif [ "${NEXUS_MIC_REINSTALL:-0}" != "1" ] && [ -x "$MIC_INSTALLED/Contents/MacOS/NexusMicrophone" ] &&
    { [ "$MIC_CURRENT" = "$MIC_HASH" ] || grep -Fxq -- "$MIC_CURRENT" "$MIC/Resources/compatible-source-hashes"; }; then
    echo "Nexus Microphone is up to date in $MIC_INSTALLED. Left it in place."
else
    STAGE="$(mktemp -d /tmp/nexus-mic.XXXXXX)"
    cp -R "$MIC_BUNDLED" "$STAGE/NexusMicrophone.driver"

    # A running Nexus maps the driver's shared files. It quits before they are removed.
    if pgrep -x Nexus >/dev/null 2>&1; then
        osascript -e 'tell application id "local.nexus.macos" to quit' >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            pgrep -x Nexus >/dev/null 2>&1 || break
            sleep 0.5
        done
        pkill -x Nexus >/dev/null 2>&1 || true
    fi

    INSTALLED=0
    if [ -d "$MIC_SYSTEM" ] || [ ! -w "/Library/Audio/Plug-Ins/HAL" ]; then
        # rm before cp: copying over the loaded binary keeps its inode and coreaudiod kills the helper for an invalid signature.
        if osascript -e "do shell script \"rm -rf '$MIC_SYSTEM' && cp -R '$STAGE/NexusMicrophone.driver' '$MIC_SYSTEM' && chown '$(id -un):_coreaudiod' '$MIC_SYSTEM/Contents/Resources/nexus-microphone' '$MIC_SYSTEM/Contents/Resources/nexus-microphone-live' && chmod 640 '$MIC_SYSTEM/Contents/Resources/nexus-microphone' '$MIC_SYSTEM/Contents/Resources/nexus-microphone-live' && killall coreaudiod\" with administrator privileges"; then
            INSTALLED=1
            rm -rf "$MIC_HOME"
        fi
    else
        mkdir -p "$HOME/Library/Audio/Plug-Ins/HAL"
        rm -rf "$MIC_HOME"
        cp -R "$STAGE/NexusMicrophone.driver" "$MIC_HOME"
        killall coreaudiod || true
        INSTALLED=1
    fi
    rm -rf "$STAGE"
    if [ "$INSTALLED" -ne 1 ]; then
        echo "Nexus Microphone driver was not replaced. macOS will keep hiding it until the driver in /Library/Audio/Plug-Ins/HAL is updated."
    else
        # launchd starts coreaudiod again. Wait for it before anything opens an audio device.
        for _ in $(seq 1 20); do
            pgrep -x coreaudiod >/dev/null 2>&1 && break
            sleep 0.5
        done
        echo "Installed Nexus Microphone."
    fi
fi
if [ -d "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver.off" ]; then
    echo "An old copy sits at /Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver.off. Remove it with: sudo rm -rf /Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver.off"
fi

DAL="$OUT/NexusCamera.plugin/Contents"
mkdir -p "$DAL/MacOS"
clang -bundle -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -Wno-deprecated-declarations \
    -framework CoreMedia -framework CoreMediaIO -framework CoreVideo -framework CoreFoundation \
    -o "$DAL/MacOS/NexusCamera" \
    features/remote-camera/camera-plugin/NexusCameraPlugin.c
cp features/remote-camera/camera-plugin/Info.plist "$DAL/Info.plist"
codesign --force --sign "$SIGN" "$OUT/NexusCamera.plugin"

# The OBS source rides in the bundle; Settings › OBS plug-in copies it into OBS on any Mac.
NEXUS_SIGN="$SIGN" ./Scripts/install-obs-plugin.sh --bundle "$APP/Contents/Resources" \
    || echo "The OBS plug-in was not built into the bundle: Settings will say so."
codesign --force --sign "$SIGN" --entitlements App/Nexus.entitlements "$APP"
echo "Built $APP (arm64 and x86_64)"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$APP" || true
OBS_PLUGIN="${HOME}/Library/Application Support/obs-studio/plugins/nexus-camera.plugin"
OBS_BUNDLED="$APP/Contents/Resources/nexus-camera.plugin"
OBS_HASH="$(cat "$OBS_BUNDLED/Contents/Resources/source-hash" 2>/dev/null || true)"
if [ -d "/Applications/OBS.app" ] && [ -d "$OBS_BUNDLED" ]; then
    if [ -n "$OBS_HASH" ] && [ -x "$OBS_PLUGIN/Contents/MacOS/nexus-camera" ] &&
        [ "$(cat "$OBS_PLUGIN/Contents/Resources/source-hash" 2>/dev/null || true)" = "$OBS_HASH" ]; then
        echo "Nexus Camera for OBS is up to date. Left it in place."
    else
        mkdir -p "$(dirname "$OBS_PLUGIN")"
        rm -rf "$OBS_PLUGIN"
        cp -R "$OBS_BUNDLED" "$OBS_PLUGIN"
        echo "Installed Nexus Camera for OBS. Quit OBS and open it again."
    fi
fi
