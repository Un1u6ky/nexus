#!/bin/bash
# Wraps the built App/Nexus.app into an installer package that puts it into /Applications.
# Run ./Scripts/package-app.sh first: this script packs the bundle as it is and does not build or sign it.
# The package itself is not signed (that needs a Developer ID Installer certificate), so on another Mac
# Gatekeeper asks once, as it does for the app. The Nexus Microphone driver stays inside the app; the
# Phone microphone page installs it, as before.
# Output: nexus-macos/build/Nexus-<version>.pkg, or Nexus-<version>-Intel.pkg with NEXUS_ARCH=x86_64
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

BUILD="build/pkg"
ROOT="$BUILD/root"
rm -rf "$BUILD"
mkdir -p "$ROOT/Applications"
ditto "$APP" "$ROOT/Applications/Nexus.app"
codesign --verify --deep --strict "$ROOT/Applications/Nexus.app"

# The driver's two shared files are 640 so that coreaudiod's group alone reads them once installed. In the
# package they would land as root's and stop the user from verifying the app's signature. The install from
# the Phone microphone page sets their owner and mode again.
chmod 644 "$ROOT"/Applications/Nexus.app/Contents/Resources/NexusMicrophone.driver/Contents/Resources/nexus-microphone*

# Not relocatable: otherwise the installer finds a registered copy elsewhere (App/Nexus.app in this checkout)
# and upgrades that one instead of writing /Applications.
COMPONENTS="$BUILD/component.plist"
pkgbuild --analyze --root "$ROOT" "$COMPONENTS" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$COMPONENTS"
plutil -replace 0.BundleIsVersionChecked -bool NO "$COMPONENTS"
plutil -replace 0.BundleOverwriteAction -string upgrade "$COMPONENTS"

INFO="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")"
pkgbuild --root "$ROOT" --component-plist "$COMPONENTS" --identifier "$BUNDLE_ID.pkg" --version "$VERSION" \
    --install-location / "$BUILD/Nexus-component.pkg" >/dev/null

PKG="build/Nexus-$VERSION$SUFFIX.pkg"
rm -f "$PKG"
# The installer refuses a Mac of the other kind instead of installing an app that would not open there.
productbuild --synthesize --package "$BUILD/Nexus-component.pkg" "$BUILD/distribution.xml" >/dev/null
sed -i '' "s/hostArchitectures=\"[^\"]*\"/hostArchitectures=\"${NEXUS_ARCH:-arm64}\"/" "$BUILD/distribution.xml"
grep -q "hostArchitectures=\"${NEXUS_ARCH:-arm64}\"" "$BUILD/distribution.xml"
productbuild --distribution "$BUILD/distribution.xml" --package-path "$BUILD" "$PKG" >/dev/null
echo "Built $(pwd)/$PKG ($BUNDLE_ID.pkg, version $VERSION)"
