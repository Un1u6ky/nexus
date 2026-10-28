#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(cd .. && pwd)"
ICONS="$ROOT/assets/macos"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="App/Nexus.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nexus" "$APP/Contents/MacOS/Nexus"
cp App/Info.plist "$APP/Contents/Info.plist"
cp "$ICONS/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICONS/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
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
if [ -d "$MIC_SYSTEM" ] || [ -d "$MIC_HOME" ]; then
    echo "Nexus Microphone driver is already installed; leaving it in place."
else
    MIC="$MIC_HOME/Contents"
    mkdir -p "$MIC/MacOS"
    clang -bundle -O2 -framework CoreAudio -framework CoreFoundation \
        -o "$MIC/MacOS/NexusMicrophone" \
        features/remote-audio/microphone-driver/NexusMicrophone.c
    cp features/remote-audio/microphone-driver/Info.plist "$MIC/Info.plist"
    codesign --force --sign "$SIGN" "$MIC_HOME"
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
