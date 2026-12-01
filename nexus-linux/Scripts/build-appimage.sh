#!/usr/bin/env bash
# Builds Nexus as an AppImage: one file that runs without installing, on most current distributions.
#
#   ./Scripts/build-appimage.sh
#
# The AppImage carries Qt, FFmpeg, and the other libraries the app links, but not glibc, the graphics
# drivers, or the libraries that load the system's own plug-ins (PipeWire, VA-API). So build it on the
# oldest distribution it should run on: built on Ubuntu 24.04 it runs on Ubuntu 24.04 and later,
# Debian 13, Fedora 40 and later, Arch, and Manjaro.
# It needs what a build from source needs (Scripts/install-deps.sh, Rust) and downloads linuxdeploy,
# its Qt plug-in, and appimagetool into build-appimage/tools the first time.
# The app is built in build-appimage/, so app/Nexus is left alone. Output: nexus-linux/dist/
set -euo pipefail
cd "$(dirname "$0")/.."
LINUX="$(pwd)"
export PATH="$PATH:$HOME/.cargo/bin"

case "$(uname -m)" in
    x86_64|aarch64) machine="$(uname -m)" ;;
    *) echo "Unsupported machine $(uname -m)." >&2; exit 1 ;;
esac
version="$(sed -n 's/^project(Nexus VERSION \([0-9.]*\).*/\1/p' CMakeLists.txt)"
qmake="$(command -v qmake6 || true)"
[ -n "$qmake" ] || { echo "qmake6 is missing: install the Qt 6 development tools (Scripts/install-deps.sh)." >&2; exit 1; }

BUILD="$LINUX/build-appimage"
TOOLS="$BUILD/tools"
mkdir -p "$TOOLS"
# The tools are AppImages themselves; extracted on each run, they need no FUSE on this computer.
export APPIMAGE_EXTRACT_AND_RUN=1
fetch() {
    [ -x "$TOOLS/$1" ] && return
    echo "Downloading $1"
    curl -fsSL -o "$TOOLS/$1.part" "$2"
    chmod +x "$TOOLS/$1.part"
    mv "$TOOLS/$1.part" "$TOOLS/$1"
}
fetch linuxdeploy "https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-$machine.AppImage"
fetch linuxdeploy-plugin-qt "https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-$machine.AppImage"
# appimagetool from AppImage/appimagetool puts in the static runtime: the AppImage needs fusermount3
# on the computer it runs on, not the old libfuse2 that current distributions leave out.
fetch appimagetool "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-$machine.AppImage"

# The core, then the window in Release, in a folder of its own.
(cd .. && cargo build -p nexus-ffi --release)
cmake -S . -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DNEXUS_APP_DIR="$BUILD/app" >/dev/null
cmake --build "$BUILD" --target Nexus --parallel

APPDIR="$BUILD/AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib/nexus" "$APPDIR/usr/share/nexus" "$APPDIR/usr/share/applications"
strip -o "$APPDIR/usr/bin/nexus" "$BUILD/app/Nexus"
# The launcher names the program inside the AppImage; Nexus writes its own, pointing at the AppImage file.
sed -e 's|^Exec=.*|Exec=nexus %U|' -e '/^TryExec=/d' packaging/nexus.desktop > "$APPDIR/usr/share/applications/nexus.desktop"
for size in 48 64 128 256 512; do
    mkdir -p "$APPDIR/usr/share/icons/hicolor/${size}x${size}/apps"
    cp "../assets/linux/nexus-$size.png" "$APPDIR/usr/share/icons/hicolor/${size}x${size}/apps/nexus.png"
done
# Settings › Install runs it through pkexec; Settings › Security › Install puts the polkit rule in the system.
install -m 0755 packaging/install-extra.sh "$APPDIR/usr/lib/nexus/install-extra"
cp packaging/local.nexus.pair.policy "$APPDIR/usr/share/nexus/"
cp ../LICENSE "$APPDIR/usr/share/nexus/LICENSE"

# The libraries, Qt and its Wayland and X11 plug-ins. Left to the system:
# - PipeWire: its client library loads the SPA plug-ins from the folder its own distribution built in.
# - VA-API: libva loads the graphics driver, which needs a libva as new as the one it was built with.
#   AppRun takes the copy in usr/lib/fallback only on a system without libva.
export QMAKE="$qmake"
export EXTRA_PLATFORM_PLUGINS="libqwayland-egl.so;libqwayland-generic.so"
export NO_STRIP=1
"$TOOLS/linuxdeploy" --appdir "$APPDIR" \
    --executable "$APPDIR/usr/bin/nexus" \
    --desktop-file "$APPDIR/usr/share/applications/nexus.desktop" \
    --icon-file "$APPDIR/usr/share/icons/hicolor/256x256/apps/nexus.png" \
    --exclude-library 'libpipewire-0.3.so*' \
    --exclude-library 'libva.so*' --exclude-library 'libva-drm.so*' --exclude-library 'libva-x11.so*' --exclude-library 'libva-wayland.so*' \
    --plugin qt

mkdir -p "$APPDIR/usr/lib/fallback"
for library in libva.so.2 libva-drm.so.2 libva-x11.so.2; do
    cp -L "$(ldconfig -p | awk -v s="$library" '$1 == s { print $NF; exit }')" "$APPDIR/usr/lib/fallback/$library"
done
rm -f "$APPDIR/AppRun"
cat > "$APPDIR/AppRun" <<'APPRUN'
#!/bin/sh
# Starts Nexus inside the AppImage. The runtime sets APPDIR (where the AppImage is mounted) and APPIMAGE.
here="$(dirname "$(readlink -f "$0")")"
export APPDIR="${APPDIR:-$here}"
# libva and its two companions from the system when it has them all, the copies of the AppImage otherwise.
for library in libva.so.2 libva-drm.so.2 libva-x11.so.2; do
    found=""
    for folder in "/usr/lib/$(uname -m)-linux-gnu" /usr/lib64 /usr/lib; do
        [ -e "$folder/$library" ] && found=1 && break
    done
    if [ -z "$found" ]; then
        export LD_LIBRARY_PATH="$APPDIR/usr/lib/fallback${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        break
    fi
done
exec "$APPDIR/usr/bin/nexus" "$@"
APPRUN
chmod 0755 "$APPDIR/AppRun"

mkdir -p dist
output="$LINUX/dist/Nexus-$version-$machine.AppImage"
ARCH="$machine" VERSION="$version" "$TOOLS/appimagetool" --no-appstream "$APPDIR" "$output"
echo "$output"
