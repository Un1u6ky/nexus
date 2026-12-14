#!/bin/sh
# Writes latest.json and latest.json.sig for a release folder, signed with the offline release key.
# Upload both files with the release: without them older Nexus versions never see the update.
#
#   Scripts/sign-release.sh <release folder> <version> [notes.txt] [min_version]
#
# The key is ~/.nexus-release/update-signing.key unless NEXUS_RELEASE_KEY names another file.
set -eu
dir=${1:?release folder}
version=${2:?version, such as 1.1}
notes=${3:-}
min=${4:-}
key=${NEXUS_RELEASE_KEY:-$HOME/.nexus-release/update-signing.key}
root=$(cd "$(dirname "$0")/.." && pwd)

cargo build --manifest-path "$root/Cargo.toml" -p nexus-cli --release --quiet
nexus="$root/target/release/nexus"
set -- "$dir" --key "$key" --version "$version" --date "$(date -u +%Y-%m-%d)"
[ -n "$notes" ] && set -- "$@" --notes "$notes"
[ -n "$min" ] && set -- "$@" --min-version "$min"
"$nexus" release-sign "$@"
# The same check the apps make, with the keys built into this checkout.
"$nexus" release-verify "$dir" > /dev/null
echo "latest.json and latest.json.sig written to $dir"
# SideStore/AltStore source, when the folder has the .ipa: SideStore polls
# releases/latest/download/sidestore.json and offers a newer .ipa from there.
if ls "$dir"/*.ipa > /dev/null 2>&1; then
    python3 "$root/Scripts/make-sidestore-source.py" "$dir"
fi
