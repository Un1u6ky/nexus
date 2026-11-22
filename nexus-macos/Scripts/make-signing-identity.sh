#!/bin/bash
# Makes the "Nexus Release" code-signing identity once, in the login keychain. package-app.sh then signs every build
# with it instead of an ad-hoc signature.
#
# Why: macOS ties Accessibility, Screen Recording, and Microphone to the app's signature. An ad-hoc signature is the
# hash of one build, so after each update the Mac treats Nexus as a new app and asks for all of them again. A signature
# from one certificate stays the same across versions. The keychain item with the device key still asks for the Mac
# password once per update: without a Team ID the keychain records each build's hash in the item's partition list. It does not make
# Gatekeeper accept a downloaded app (that needs a paid Apple Developer ID); users still clear the quarantine once.
#
# The certificate is self-signed and lives only on this Mac. Nobody else installs or trusts it. Back up the .p12 this
# script prints: a release signed with another certificate makes every user grant the permissions again.
set -euo pipefail

NAME="Nexus Release"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\""; then
    echo "\"$NAME\" is already in the login keychain."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

# The system's own openssl writes a PKCS#12 file the keychain can read.
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 7300 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null
PASSWORD="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD"

security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign
# Trusted for code signing on this Mac only, so codesign accepts it. macOS asks for the login password here.
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

BACKUP="$HOME/Documents/Nexus Release signing.p12"
cp "$WORK/identity.p12" "$BACKUP"
echo "Made \"$NAME\". package-app.sh signs with it from now on."
echo "Backup: $BACKUP (password $PASSWORD). Keep both somewhere safe and off this Mac."
