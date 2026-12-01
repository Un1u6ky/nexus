#!/bin/sh
# Runs as root after the package is installed or upgraded (deb, rpm, and Arch alike). On Arch nfpm
# wraps it into post_install and post_upgrade, so it ends without exit.
# Applies what the package put under /usr/lib now, so nothing waits for a restart. A failure here
# never fails the install: Nexus works without the camera, and the files apply at the next boot.

# Nexus Camera. v4l2loopback is a recommended package; with Secure Boot on, its module loads only
# after the key the system asked for (MOK) is enrolled at the next restart.
if ! [ -e /sys/module/v4l2loopback ]; then
    modprobe v4l2loopback 2>/dev/null ||
        echo "Nexus Camera loads after a restart. With Secure Boot on, enroll the key the system asks for (MOK) at that restart."
fi

# Larger socket buffers for remote desktop.
sysctl -q -p /usr/lib/sysctl.d/60-nexus.conf >/dev/null 2>&1 || true
