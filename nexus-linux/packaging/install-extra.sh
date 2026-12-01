#!/bin/sh
# Installs what Nexus can use but does not need, with this system's package manager. The Install buttons
# in Settings › Drivers and plug-ins run it through pkexec, so it runs as root and takes one word only:
#   camera  the v4l2loopback module for Nexus Camera, then loads it
#   files   the Python extension of Files (Nautilus), for Share with Nexus in the menu itself
#   pairing the polkit rule for pairing, whose text is the second argument: Nexus as an AppImage brings
#           it but cannot put it in the system. From an AppImage Nexus hands this script's text to
#           pkexec's shell, since root cannot read the mounted AppImage.
# The package installs it as /usr/lib/nexus/install-extra; the AppImage holds it at the same path.
# Exit codes, read by Nexus: 0 done, 3 no such package in this system's repositories,
# 4 the camera module is there but did not load (with Secure Boot on: restart and enroll the key), 1 anything else.
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
# English output: available() reads "Candidate:" from apt-cache.
export LC_ALL=C

what="${1:-}"
case "$what" in
    camera|files|pairing) ;;
    *) echo "Usage: install-extra camera|files|pairing" >&2; exit 1 ;;
esac

if [ "$what" = pairing ]; then
    case "${2:-}" in
        *'<action id="local.nexus.pair">'*) ;;
        *) echo "No polkit rule for Nexus was given." >&2; exit 1 ;;
    esac
    mkdir -p /usr/share/polkit-1/actions &&
        printf '%s\n' "$2" > /usr/share/polkit-1/actions/local.nexus.pair.policy || exit 1
    exit 0
fi

# shellcheck disable=SC1091
. /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in
    *" debian "*|*" ubuntu "*) family=deb ;;
    *" fedora "*|*" rhel "*) family=fedora ;;
    *" arch "*) family=arch ;;
    *) echo "Unknown distribution '${ID:-}'." >&2; exit 3 ;;
esac

# True when the repositories have the package.
available() {
    case "$family" in
        deb) [ -n "$(apt-cache policy "$1" 2>/dev/null | sed -n 's/^ *Candidate: //p' | grep -v '(none)')" ] ;;
        fedora) dnf -q list "$1" >/dev/null 2>&1 ;;
        arch) pacman -Si "$1" >/dev/null 2>&1 ;;
    esac
}

install_packages() {
    for package in "$@"; do
        available "$package" || { echo "No package $package in this system's repositories." >&2; exit 3; }
    done
    case "$family" in
        deb) DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
        fedora) dnf install -y "$@" ;;
        # No -y: a sync without a full upgrade would leave Arch half upgraded.
        arch) pacman -S --needed --noconfirm "$@" ;;
    esac || exit 1
}

# The package lists may be old on Debian and Ubuntu; dnf refreshes its own.
[ "$family" = deb ] && apt-get update -q >/dev/null 2>&1

if [ "$what" = files ]; then
    case "$family" in
        deb) install_packages python3-nautilus ;;
        fedora) install_packages nautilus-python ;;
        arch) install_packages python-nautilus ;;
    esac
    exit 0
fi

# Nexus Camera. A build from source without Scripts/install-deps.sh has no settings for the module yet.
if [ ! -e /usr/lib/modprobe.d/nexus-camera.conf ] && [ ! -e /etc/modprobe.d/nexus-camera.conf ]; then
    echo 'options v4l2loopback devices=1 video_nr=42 card_label="Nexus Camera" exclusive_caps=1' > /etc/modprobe.d/nexus-camera.conf
    echo v4l2loopback > /etc/modules-load.d/nexus-camera.conf
fi
if ! modinfo v4l2loopback >/dev/null 2>&1; then
    kernel="$(uname -r)"
    case "$family" in
        deb)
            # Ubuntu ships the module signed for its own kernels: no key to enroll with Secure Boot.
            if available "linux-main-modules-v4l2loopback-$kernel"; then
                install_packages "linux-main-modules-v4l2loopback-$kernel"
            else
                install_packages v4l2loopback-dkms
            fi
            ;;
        fedora)
            # In RPM Fusion; akmod builds the module for the running kernel.
            install_packages v4l2loopback
            akmods --kernels "$kernel" >/dev/null 2>&1 || true
            ;;
        arch)
            # Manjaro has the module built for each of its kernels (linux66-v4l2loopback); Arch builds it with DKMS.
            kernel_package="$(pacman -Qqo "/usr/lib/modules/$kernel/vmlinuz" 2>/dev/null || echo linux)"
            if available "$kernel_package-v4l2loopback"; then
                install_packages "$kernel_package-v4l2loopback"
            else
                install_packages v4l2loopback-dkms "$kernel_package-headers"
            fi
            ;;
    esac
fi
[ -e /sys/module/v4l2loopback ] || modprobe v4l2loopback || exit 4
exit 0
