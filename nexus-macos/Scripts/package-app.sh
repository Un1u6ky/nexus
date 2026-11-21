#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(cd .. && pwd)"
ICONS="$ROOT/assets/macos"

# Only the app: the test programs use @testable and build in debug (swift run).
swift build -c release --product Nexus
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="App/Nexus.app"
# The app installs an agent that removes Nexus Microphone once the bundle is gone. Deleting the bundle
# below would start it in the middle of this install, so it stays off until the new app starts it again.
launchctl bootout "gui/$(id -u)/local.nexus.macos.remove-microphone" >/dev/null 2>&1 || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nexus" "$APP/Contents/MacOS/Nexus"
cp App/Info.plist "$APP/Contents/Info.plist"
cp "$ICONS/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICONS/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
rm -rf "$APP/Contents/Resources/ru.lproj"
cp -R App/ru.lproj "$APP/Contents/Resources/ru.lproj"
mkdir -p "$APP/Contents/Resources/en.lproj"
chmod +x "$APP/Contents/MacOS/Nexus"

SYNC="$APP/Contents/PlugIns/NexusFinderSync.appex/Contents"
mkdir -p "$SYNC/MacOS"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SIGN="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
if [ -z "$SIGN" ]; then
    SIGN="-"
fi
swiftc -parse-as-library -module-name NexusFinderSync -O -swift-version 5 \
    -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework AppKit -framework FinderSync \
    -Xlinker -bundle \
    -o "$SYNC/MacOS/NexusFinderSync" \
    features/file-transfer/finder-sync/FinderSync.swift
cp features/file-transfer/finder-sync/Info.plist "$SYNC/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/FinderSync.entitlements "$APP/Contents/PlugIns/NexusFinderSync.appex"

CAM="$APP/Contents/Library/SystemExtensions/NexusCamera.appex/Contents"
mkdir -p "$CAM/MacOS"
swiftc -parse-as-library -module-name NexusCamera -O -swift-version 5 \
    -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework Foundation -framework CoreMedia -framework CoreMediaIO -framework CoreVideo \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$CAM/MacOS/NexusCamera" \
    features/remote-camera/camera-extension/CameraExtension.swift
cp features/remote-camera/camera-extension/Info.plist "$CAM/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/CameraExtension.entitlements "$APP/Contents/Library/SystemExtensions/NexusCamera.appex"

MIC_SYSTEM="/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
MIC_HOME="$HOME/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
MIC_SOURCE="features/remote-audio/microphone-driver"
# Replacing the driver restarts coreaudiod. Doing that on every build, while Nexus still has the
# driver's shared files open, could leave coreaudiod spinning and every audio device stuck.
# The driver is replaced only when its source or signing identity changed.
# NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh replaces it anyway.
MIC_HASH="$( { cat "$MIC_SOURCE/NexusMicrophone.c" "$MIC_SOURCE/Info.plist"; printf '%s' "$SIGN"; } | shasum -a 256 | cut -d' ' -f1)"
if [ -d "$MIC_SYSTEM" ]; then
    MIC_INSTALLED="$MIC_SYSTEM"
else
    MIC_INSTALLED="$MIC_HOME"
fi
MIC_CURRENT="$(cat "$MIC_INSTALLED/Contents/Resources/source-hash" 2>/dev/null || true)"
if [ "${NEXUS_MIC_REINSTALL:-0}" != "1" ] && [ "$MIC_CURRENT" = "$MIC_HASH" ] && [ -x "$MIC_INSTALLED/Contents/MacOS/NexusMicrophone" ]; then
    echo "Nexus Microphone is up to date in $MIC_INSTALLED. Left it in place."
else
    STAGE="$(mktemp -d /tmp/nexus-mic.XXXXXX)"
    MIC="$STAGE/NexusMicrophone.driver/Contents"
    mkdir -p "$MIC/MacOS" "$MIC/Resources"
    clang -bundle -O2 -framework CoreAudio -framework CoreFoundation \
        -o "$MIC/MacOS/NexusMicrophone" \
        "$MIC_SOURCE/NexusMicrophone.c"
    cp "$MIC_SOURCE/Info.plist" "$MIC/Info.plist"
    : > "$MIC/Resources/nexus-microphone"
    : > "$MIC/Resources/nexus-microphone-live"
    chmod 666 "$MIC/Resources/nexus-microphone" "$MIC/Resources/nexus-microphone-live"
    printf '%s\n' "$MIC_HASH" > "$MIC/Resources/source-hash"
    # Signed here as the user. Root cannot use the Apple Development identity, and copying keeps the signature.
    codesign --force --sign "$SIGN" "$STAGE/NexusMicrophone.driver"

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
        if osascript -e "do shell script \"rm -rf '$MIC_SYSTEM' && cp -R '$STAGE/NexusMicrophone.driver' '$MIC_SYSTEM' && chmod 666 '$MIC_SYSTEM/Contents/Resources/nexus-microphone' '$MIC_SYSTEM/Contents/Resources/nexus-microphone-live' && killall coreaudiod\" with administrator privileges"; then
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

DAL="App/NexusCamera.plugin/Contents"
mkdir -p "$DAL/MacOS"
clang -bundle -O2 -Wno-deprecated-declarations -framework CoreMedia -framework CoreMediaIO -framework CoreVideo -framework CoreFoundation \
    -o "$DAL/MacOS/NexusCamera" \
    features/remote-camera/camera-plugin/NexusCameraPlugin.c
cp features/remote-camera/camera-plugin/Info.plist "$DAL/Info.plist"
codesign --force --sign "$SIGN" "App/NexusCamera.plugin"

codesign --force --sign "$SIGN" --entitlements App/Nexus.entitlements "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$APP" || true
echo "Built $APP"
./Scripts/install-obs-plugin.sh || echo "OBS plugin was not installed. Install OBS, then run ./Scripts/install-obs-plugin.sh"
