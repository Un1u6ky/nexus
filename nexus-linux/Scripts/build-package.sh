#!/usr/bin/env bash
# Builds an installable Nexus package with nfpm: a .deb, an .rpm, or an Arch package (.pkg.tar.zst).
#
#   ./Scripts/build-package.sh            the format of this distribution (from /etc/os-release)
#   ./Scripts/build-package.sh deb        or rpm, or archlinux
#
# Build each package on its own family of distributions: the .deb on Ubuntu or Debian, the .rpm on
# Fedora, the Arch package on Arch or Manjaro. The app links that system's libraries (FFmpeg has a
# different version in each), so a package built elsewhere would not start there.
# It needs what a build from source needs (Scripts/install-deps.sh, Rust) and nfpm
# (https://nfpm.goreleaser.com). The app is built in build-package/, so app/Nexus is left alone.
# Output: nexus-linux/dist/
set -euo pipefail
cd "$(dirname "$0")/.."
LINUX="$(pwd)"
export PATH="$PATH:$HOME/.cargo/bin:$HOME/.local/bin"

format="${1:-}"
if [ -z "$format" ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    case " ${ID:-} ${ID_LIKE:-} " in
        *" debian "*|*" ubuntu "*) format=deb ;;
        *" fedora "*|*" rhel "*|*" suse "*|*" opensuse "*) format=rpm ;;
        *" arch "*) format=archlinux ;;
        *) echo "Unknown distribution '${ID:-}'. Say the format: deb, rpm, or archlinux." >&2; exit 1 ;;
    esac
fi
case "$format" in
    deb|rpm|archlinux) ;;
    *) echo "Unknown format '$format'. Use deb, rpm, or archlinux." >&2; exit 1 ;;
esac
command -v nfpm >/dev/null || { echo "nfpm is missing. Install it from https://nfpm.goreleaser.com/install/" >&2; exit 1; }

case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *) echo "Unsupported machine $(uname -m)." >&2; exit 1 ;;
esac
version="$(sed -n 's/^project(Nexus VERSION \([0-9.]*\).*/\1/p' CMakeLists.txt)"

# The core, then the window in Release, in a folder of its own.
(cd .. && cargo build -p nexus-ffi --release)
BUILD="$LINUX/build-package"
cmake -S . -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DNEXUS_APP_DIR="$BUILD/app" >/dev/null
cmake --build "$BUILD" --target Nexus --parallel

STAGE="$BUILD/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
strip -o "$STAGE/nexus" "$BUILD/app/Nexus"

# The libraries the binary links, written the way this distribution's own packages name them.
case "$format" in
    deb)
        shlibs="$BUILD/shlibs"
        mkdir -p "$shlibs/debian"
        printf 'Source: nexus\n\nPackage: nexus\nArchitecture: any\n' > "$shlibs/debian/control"
        libraries="$(cd "$shlibs" && dpkg-shlibdeps -O -e "$STAGE/nexus" 2>/dev/null | sed -n 's/^shlibs:Depends=//p' | tr ',' '\n' | sed 's/^ *//')"
        ;;
    rpm)
        libraries="$(objdump -p "$STAGE/nexus" | awk '/NEEDED/ { print $2 "()(64bit)" }')"
        ;;
    archlinux)
        libraries=""
        ;;
esac

# nfpm.yaml with the marks filled; each library becomes one line of this format's depends.
CONFIG="$BUILD/nfpm.yaml"
LIBRARIES="$libraries" awk -v arch="$arch" -v version="$version" -v stage="$STAGE" -v mark="\"@LIBRARIES_$(echo "$format" | tr a-z A-Z)@\"" '
    /"@LIBRARIES_[A-Z]*@"/ {
        if (index($0, mark)) {
            indent = $0; sub(/-.*/, "", indent)
            n = split(ENVIRON["LIBRARIES"], list, "\n")
            for (i = 1; i <= n; i++) if (list[i] != "") print indent "- \"" list[i] "\""
        }
        next
    }
    { gsub(/@ARCH@/, arch); gsub(/@VERSION@/, version); gsub(/@STAGE@/, stage); print }
' packaging/nfpm.yaml > "$CONFIG"

mkdir -p dist
nfpm package --config "$CONFIG" --packager "$format" --target dist/
