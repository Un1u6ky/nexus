#!/usr/bin/env bash
# Installs the pinned nfpm release on a Linux x86_64 build machine after checking its SHA-256.
set -euo pipefail

version="${NFPM_VERSION:-2.49.2}"
if [ "$(uname -s)" != "Linux" ] || [ "$(uname -m)" != "x86_64" ]; then
    echo "This helper installs the Linux x86_64 nfpm build." >&2
    exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
base="https://github.com/goreleaser/nfpm/releases/download/v${version}"
archive="nfpm_${version}_Linux_x86_64.tar.gz"
curl -fsSL -o "$tmp/$archive" "$base/$archive"
curl -fsSL -o "$tmp/checksums.txt" "$base/checksums.txt"
(
    cd "$tmp"
    awk -v archive="$archive" '$2 == archive' checksums.txt > expected.txt
    tested="$(wc -l < expected.txt | tr -d ' ')"
    [ "$tested" = "1" ] || { echo "nfpm archive checksum not found exactly once" >&2; exit 1; }
    sha256sum --strict --check expected.txt
)
tar -xzf "$tmp/$archive" -C "$tmp" nfpm
mkdir -p "$HOME/.local/bin"
install -m 0755 "$tmp/nfpm" "$HOME/.local/bin/nfpm"
"$HOME/.local/bin/nfpm" --version
