#!/usr/bin/env bash
# One-time setup for building and running Nexus on Ubuntu 24.04 or newer.
# Installs the build libraries, the Nautilus Python package for Share with Nexus
# in the Files menu, the Nexus Camera loopback device, and the
# polkit action that asks for the password when a new device pairs.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    exec sudo "$0" "$@"
fi

apt-get update
apt-get install -y \
    cmake g++ qt6-base-dev qt6-wayland qt6-gtk-platformtheme libgl-dev libxkbcommon-dev libx11-dev \
    libavdevice-dev libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libva-dev \
    libpipewire-0.3-dev libei-dev libssl-dev libavahi-client-dev libsecret-1-dev \
    v4l2loopback-dkms v4l-utils \
    python3-nautilus wireplumber

# The same files the Nexus package installs, from packaging/: the Nexus Camera loopback device,
# larger socket buffers for remote desktop, and the polkit action for pairing approval.
PACKAGING="$(cd "$(dirname "$0")/../packaging" && pwd)"

# Nexus Camera: one loopback device that apps see as a normal camera.
install -m 644 "$PACKAGING/nexus-camera.modprobe.conf" /etc/modprobe.d/nexus-camera.conf
install -m 644 "$PACKAGING/nexus-camera.modules-load.conf" /etc/modules-load.d/nexus-camera.conf
modprobe -r v4l2loopback 2>/dev/null || true
modprobe v4l2loopback || echo "Nexus Camera loads after a reboot. With Secure Boot on, enroll the key Ubuntu asked for (MOK) at that reboot."

# Remote desktop: a 50 Mbit/s picture arrives in bursts that a 200 KB socket buffer drops.
install -m 644 "$PACKAGING/60-nexus.sysctl.conf" /etc/sysctl.d/60-nexus.conf
sysctl -q -p /etc/sysctl.d/60-nexus.conf || true

# Pairing approval: the session password, like Windows Hello or Touch ID.
install -m 644 "$PACKAGING/local.nexus.pair.policy" /usr/share/polkit-1/actions/local.nexus.pair.policy

echo "Done. For hardware HEVC on NVIDIA, install the NVIDIA driver too: sudo ubuntu-drivers install"
