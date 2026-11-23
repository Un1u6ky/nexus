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
    cmake g++ qt6-base-dev qt6-wayland libgl-dev libxkbcommon-dev libx11-dev \
    libavcodec-dev libavutil-dev libswscale-dev libva-dev \
    libpipewire-0.3-dev libei-dev libssl-dev libavahi-client-dev libsecret-1-dev \
    v4l2loopback-dkms v4l-utils \
    python3-nautilus wireplumber

# Nexus Camera: one loopback device that apps see as a normal camera.
cat > /etc/modprobe.d/nexus-camera.conf <<'CONF'
options v4l2loopback devices=1 video_nr=42 card_label="Nexus Camera" exclusive_caps=1
CONF
echo v4l2loopback > /etc/modules-load.d/nexus-camera.conf
modprobe -r v4l2loopback 2>/dev/null || true
modprobe v4l2loopback || echo "Nexus Camera loads after a reboot. With Secure Boot on, enroll the key Ubuntu asked for (MOK) at that reboot."

# Remote desktop: a 50 Mbit/s picture arrives in bursts that a 200 KB socket buffer drops.
cat > /etc/sysctl.d/60-nexus.conf <<'CONF'
net.core.rmem_max=16777216
net.core.wmem_max=16777216
CONF
sysctl -q -p /etc/sysctl.d/60-nexus.conf || true

# Pairing approval: the session password, like Windows Hello or Touch ID.
cat > /usr/share/polkit-1/actions/local.nexus.pair.policy <<'POLICY'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE policyconfig PUBLIC "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/PolicyKit/1/policyconfig.dtd">
<policyconfig>
  <vendor>Nexus</vendor>
  <action id="local.nexus.pair">
    <description>Pair a new device with Nexus</description>
    <description xml:lang="ru">Сопряжение нового устройства с Nexus</description>
    <message>Allow a new device to pair with this computer.</message>
    <message xml:lang="ru">Разрешить новому устройству сопряжение с этим компьютером.</message>
    <defaults>
      <allow_any>auth_self</allow_any>
      <allow_inactive>auth_self</allow_inactive>
      <allow_active>auth_self</allow_active>
    </defaults>
  </action>
</policyconfig>
POLICY

echo "Done. For hardware HEVC on NVIDIA, install the NVIDIA driver too: sudo ubuntu-drivers install"
