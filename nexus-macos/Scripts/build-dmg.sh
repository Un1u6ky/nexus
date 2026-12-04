#!/bin/bash
# Wraps the built App/Nexus.app into a disk image to hand out: Nexus.app and a link to /Applications to drag it
# onto. The app runs from wherever it is copied, so this is the portable form of Nexus for the Mac.
# Run ./Scripts/package-app.sh first: this script packs the bundle as it is and does not build or sign it.
# The image is not signed or notarized, so on another Mac Gatekeeper asks once, as it does for the app.
# The Nexus Microphone driver stays inside the app; the Phone microphone page installs it, as before.
# Output: nexus-macos/build/Nexus-<version>.dmg, or Nexus-<version>-Intel.dmg with NEXUS_ARCH=x86_64
set -euo pipefail
cd "$(dirname "$0")/.."

# NEXUS_ARCH=x86_64 packs the Intel Mac app from App/Intel/Nexus.app into a file named ...-Intel.
case "${NEXUS_ARCH:-arm64}" in
    arm64) APP="App/Nexus.app"; SUFFIX="" ;;
    x86_64) APP="App/Intel/Nexus.app"; SUFFIX="-Intel" ;;
    *) echo "NEXUS_ARCH is arm64 or x86_64." >&2; exit 1 ;;
esac
if [ ! -d "$APP" ]; then
    echo "$APP is missing. Build it first with ./Scripts/package-app.sh." >&2
    exit 1
fi
codesign --verify --deep --strict "$APP"

STAGE="build/dmg/Nexus"
rm -rf build/dmg
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Nexus.app"
# The driver's two shared files are 640 so that coreaudiod's group alone reads them once installed. Copied
# from the image by another user they would stop that user from verifying the app's signature. The install
# from the Phone microphone page sets their owner and mode again.
chmod 644 "$STAGE"/Nexus.app/Contents/Resources/NexusMicrophone.driver/Contents/Resources/nexus-microphone*
codesign --verify --deep --strict "$STAGE/Nexus.app"
ln -s /Applications "$STAGE/Applications"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/Nexus-$VERSION$SUFFIX.dmg"
rm -f "$DMG"
# HFS+ and LZFSE: opens on every macOS that runs Nexus (14 and later).
hdiutil create -quiet -volname Nexus -srcfolder "$STAGE" -fs HFS+ -format ULFO "$DMG"
rm -rf build/dmg
echo "Built $(pwd)/$DMG (version $VERSION)"
