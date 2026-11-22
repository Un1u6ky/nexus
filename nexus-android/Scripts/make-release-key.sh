#!/bin/bash
# Makes the Nexus release signing key for Android once. :nexus-app:assembleRelease then signs every release APK with it.
#
# Why: Android installs an update over an installed app only when both are signed with the same key. Lose this key and
# no release can update Nexus any more: everyone would have to remove the app and install it again. Back up the
# keystore and its password this script prints, somewhere off this computer.
#
# The keystore lives outside the repository. Its path and password go into ~/.gradle/gradle.properties, which Gradle
# reads for every build and git never sees.
set -euo pipefail

STORE="${NEXUS_RELEASE_STORE:-$HOME/.android/nexus-release.jks}"
ALIAS="nexus-release"
PROPERTIES="$HOME/.gradle/gradle.properties"

if [ -f "$STORE" ]; then
    echo "$STORE already exists. Nothing was changed."
    exit 0
fi
if grep -q '^nexusReleaseStoreFile=' "$PROPERTIES" 2>/dev/null; then
    echo "$PROPERTIES already names a release keystore. Nothing was changed."
    exit 0
fi

KEYTOOL="keytool"
if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/keytool" ]; then
    KEYTOOL="$JAVA_HOME/bin/keytool"
fi

PASSWORD="$(/usr/bin/openssl rand -hex 24)"
mkdir -p "$(dirname "$STORE")" "$(dirname "$PROPERTIES")"
# PKCS12 keeps one password for the store and the key.
"$KEYTOOL" -genkeypair -storetype PKCS12 -keystore "$STORE" -storepass "$PASSWORD" \
    -alias "$ALIAS" -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Nexus" >/dev/null
chmod 600 "$STORE"

touch "$PROPERTIES"
chmod 600 "$PROPERTIES"
cat >> "$PROPERTIES" <<EOF
nexusReleaseStoreFile=$STORE
nexusReleaseStorePassword=$PASSWORD
nexusReleaseKeyAlias=$ALIAS
EOF

echo "Made the Nexus release key: $STORE"
echo "Password: $PASSWORD (also in $PROPERTIES)"
echo "Keep a copy of the keystore and this password somewhere safe and off this computer."
