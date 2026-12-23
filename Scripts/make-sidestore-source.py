#!/usr/bin/env python3
"""Writes sidestore.json, a SideStore/AltStore source, for the .ipa in a release folder.

SideStore polls the stable URL of the newest release asset and offers the version listed
first in `versions` when it differs from the installed one, so the file is uploaded with
the release next to latest.json:

    https://github.com/Un1u6ky/nexus/releases/latest/download/sidestore.json

The .ipa's size and SHA-256 come from the signed latest.json in the same folder when it is
there (and must match the file), otherwise they are computed. The bundle identifier, the
build number, the minimum iOS, and the privacy texts come from the .ipa's Info.plist, so
the source cannot drift from the app it points at.

    Scripts/make-sidestore-source.py <release folder>
"""

import argparse
import datetime
import hashlib
import json
import plistlib
import sys
import zipfile
from pathlib import Path

REPOSITORY = "Un1u6ky/nexus"
SOURCE_URL = f"https://github.com/{REPOSITORY}/releases/latest/download/sidestore.json"
RAW = f"https://raw.githubusercontent.com/{REPOSITORY}/main"
ICON_URL = f"{RAW}/assets/ios/AppIcon.png"
DESCRIPTION = (
    "Nexus connects your own devices: a Mac, a Windows PC, an iPhone, an Android phone, "
    "and Linux. It sends files, syncs the clipboard, shows one computer's screen on another, "
    "drives two computers with one pointer, and turns a phone into a camera and microphone "
    "for a computer. No account, cloud, or server is needed: devices find each other on the "
    "local network, remember each other by key, and talk directly."
)
# SideStore permission types, each with the Info.plist key that carries its text.
PERMISSIONS = [
    ("network", "NSLocalNetworkUsageDescription"),
    ("bluetooth", "NSBluetoothAlwaysUsageDescription"),
    ("camera", "NSCameraUsageDescription"),
    ("microphone", "NSMicrophoneUsageDescription"),
    ("photos", "NSPhotoLibraryUsageDescription"),
    ("contacts", "NSContactsUsageDescription"),
    ("calendars", "NSCalendarsFullAccessUsageDescription"),
    ("faceid", "NSFaceIDUsageDescription"),
]
# The only entitlement Nexus.app and both extensions carry (Nexus.entitlements and the
# appex entitlements). AltStore does not need team-identifier or application-identifier.
ENTITLEMENTS = ["com.apple.security.application-groups"]


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 16), b""):
            digest.update(block)
    return digest.hexdigest()


def app_plist(ipa):
    with zipfile.ZipFile(ipa) as archive:
        names = [name for name in archive.namelist()
                 if name.startswith("Payload/") and name.endswith(".app/Info.plist")]
        if len(names) != 1:
            raise ValueError(f"{ipa.name}: expected one Payload/*.app/Info.plist, found {len(names)}")
        return plistlib.loads(archive.read(names[0]))


def find_ipa(folder, manifest):
    if manifest is not None:
        entries = [entry for entry in manifest.get("files", []) if entry.get("kind") == "ios-ipa"]
        if len(entries) != 1:
            raise ValueError("latest.json has no single ios-ipa file; sign the folder again")
        ipa = folder / entries[0]["name"]
        if not ipa.is_file():
            raise ValueError(f"{ipa} is listed in latest.json but is not in the folder")
        return ipa, entries[0]
    ipas = sorted(folder.glob("*.ipa"))
    if len(ipas) != 1:
        raise ValueError(f"expected exactly one .ipa in {folder}, found {len(ipas)}")
    return ipas[0], None


def normalize_version(text):
    try:
        parts = [int(part) for part in text.split(".")]
    except (AttributeError, ValueError):
        raise ValueError(f"not a dotted version: {text!r}")
    while len(parts) > 2 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def build_source(folder, today=None):
    folder = Path(folder)
    manifest_path = folder / "latest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.is_file() else None
    ipa, entry = find_ipa(folder, manifest)
    plist = app_plist(ipa)
    version = plist["CFBundleShortVersionString"]
    size = ipa.stat().st_size
    digest = sha256_of(ipa)
    if entry is not None:
        if entry.get("name") != ipa.name or entry.get("size") != size or entry.get("sha256") != digest:
            raise ValueError(f"{ipa.name} does not match latest.json; sign the folder again")
        if normalize_version(manifest.get("version")) != normalize_version(version):
            raise ValueError(f"{ipa.name} is version {version}, latest.json says {manifest.get('version')}")
        release_version = manifest["version"]
        date = manifest.get("date") or (today or datetime.date.today()).isoformat()
        notes = (manifest.get("notes") or "").strip()
    else:
        release_version = version
        date = (today or datetime.date.today()).isoformat()
        notes = ""
    privacy = {key: text for key, text in sorted(plist.items())
               if key.endswith("UsageDescription") and isinstance(text, str)}
    version_entry = {
        "version": version,
        "buildVersion": str(plist["CFBundleVersion"]),
        "date": date,
        "localizedDescription": notes or f"Nexus {version}.",
        "downloadURL": f"https://github.com/{REPOSITORY}/releases/download/v{release_version}/{ipa.name}",
        "size": size,
        "sha256": digest,
    }
    if plist.get("MinimumOSVersion"):
        version_entry["minOSVersion"] = str(plist["MinimumOSVersion"])
    return {
        "name": "Nexus",
        "identifier": "local.nexus.ios.source",
        "sourceURL": SOURCE_URL,
        "subtitle": "Your devices, connected without a cloud.",
        "description": DESCRIPTION,
        "iconURL": ICON_URL,
        "website": f"https://github.com/{REPOSITORY}",
        "apps": [
            {
                "name": "Nexus",
                "bundleIdentifier": plist["CFBundleIdentifier"],
                "developerName": "Un1u6ky",
                "subtitle": "Files, clipboard, screen, and phone media between your devices.",
                "localizedDescription": DESCRIPTION,
                "iconURL": ICON_URL,
                "category": "utilities",
                "screenshots": [
                    f"{RAW}/assets/screenshots/ios-devices.png",
                    f"{RAW}/assets/screenshots/ios-share.png",
                    f"{RAW}/assets/screenshots/ios-media.png",
                ],
                "versions": [version_entry],
                "permissions": [
                    {"type": kind, "usageDescription": plist[key]}
                    for kind, key in PERMISSIONS if key in plist
                ],
                "appPermissions": {
                    "entitlements": ENTITLEMENTS,
                    "privacy": privacy,
                },
            }
        ],
        "news": [],
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("folder", help="release folder with the .ipa (and latest.json when signing)")
    args = parser.parse_args(argv)
    try:
        source = build_source(args.folder)
    except (OSError, ValueError, KeyError) as error:
        print(f"make-sidestore-source: {error}", file=sys.stderr)
        return 2
    out = Path(args.folder) / "sidestore.json"
    out.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    version = source["apps"][0]["versions"][0]
    print(f"sidestore.json written to {args.folder} (Nexus {version['version']}, {version['size']} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
