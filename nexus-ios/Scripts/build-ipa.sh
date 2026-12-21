#!/bin/bash
# Builds an unsigned Nexus .ipa for people to install with their own Apple ID (AltStore, Sideloadly).
# The --direct variant requires a signing profile with Hotspot Configuration for the app only.
# Output: nexus-ios/build/Nexus-<version>[-Direct].ipa
set -euo pipefail

IOS="$(cd "$(dirname "$0")/.." && pwd)"
HOTSPOT=NO
SUFFIX=""
case "${1:-}" in
    --direct) HOTSPOT=YES; SUFFIX="-Direct" ;;
    "") ;;
    *) echo "Usage: $0 [--direct]" >&2; exit 2 ;;
esac
BUILD="$IOS/build/ipa$SUFFIX"
ARCHIVE="$BUILD/Nexus.xcarchive"
rm -rf "$BUILD"
mkdir -p "$BUILD"

xcodebuild -project "$IOS/Nexus.xcodeproj" -scheme Nexus -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
    NEXUS_HOTSPOT="$HOTSPOT" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" \
    archive | grep -E "error:|warning: .*deprecated|ARCHIVE (SUCCEEDED|FAILED)" || true
APP="$ARCHIVE/Products/Applications/Nexus.app"
if [ ! -d "$APP" ]; then
    echo "The archive has no Nexus.app; see the xcodebuild output above." >&2
    exit 1
fi

PAYLOAD="$BUILD/Payload"
mkdir -p "$PAYLOAD"
cp -R "$APP" "$PAYLOAD/"
APP="$PAYLOAD/Nexus.app"

# The entitlements files hold $(NEXUS_BUNDLE_ID); write them out with the id this archive was built with.
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
entitlements() {
    sed "s/\$(NEXUS_BUNDLE_ID)/$BUNDLE_ID/g" "$1" > "$2"
}
entitlements "$IOS/features/media-streaming/broadcast/NexusBroadcast.entitlements" "$BUILD/broadcast.entitlements"
entitlements "$IOS/Nexus/Nexus.entitlements" "$BUILD/share.entitlements"
APP_ENTITLEMENTS="$IOS/Nexus/Nexus.entitlements"
if [ "$(/usr/libexec/PlistBuddy -c 'Print :NexusHotspotEnabled' "$APP/Info.plist")" = YES ]; then
    APP_ENTITLEMENTS="$IOS/Nexus/NexusDirect.entitlements"
fi
entitlements "$APP_ENTITLEMENTS" "$BUILD/app.entitlements"

# Inside out: frameworks and extensions first, the app last.
find "$APP" -name "*.dylib" -o -name "*.framework" | while read -r item; do
    codesign --force --sign - --timestamp=none "$item"
done
codesign --force --sign - --timestamp=none --entitlements "$BUILD/broadcast.entitlements" "$APP/PlugIns/NexusBroadcast.appex"
codesign --force --sign - --timestamp=none --entitlements "$BUILD/share.entitlements" "$APP/PlugIns/NexusShare.appex"
codesign --force --sign - --timestamp=none --entitlements "$BUILD/app.entitlements" "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
IPA="$IOS/build/Nexus-$VERSION$SUFFIX.ipa"
rm -f "$IPA"
(cd "$BUILD" && /usr/bin/zip -qry "$IPA" Payload)
echo "Built $IPA ($BUNDLE_ID, version $VERSION)"
