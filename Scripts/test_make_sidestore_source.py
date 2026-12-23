#!/usr/bin/env python3
"""Tests for make-sidestore-source.py: python3 Scripts/test_make_sidestore_source.py"""

import datetime
import hashlib
import importlib.util
import json
import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).with_name("make-sidestore-source.py")
spec = importlib.util.spec_from_file_location("make_sidestore_source", SCRIPT)
make_source = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_source)

PRIVACY = {
    "NSCameraUsageDescription": "Nexus uses the camera.",
    "NSLocalNetworkUsageDescription": "Nexus looks for your other computers.",
    "NSPhotoLibraryAddUsageDescription": "Nexus adds photos you receive.",
}


def make_ipa(folder, name="Nexus-1.4.ipa", version="1.4", build="5"):
    plist = {
        "CFBundleIdentifier": "local.nexus.ios",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "MinimumOSVersion": "17.0",
        **PRIVACY,
    }
    path = folder / name
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/Nexus.app/Info.plist", plistlib.dumps(plist))
    return path


def manifest_for(ipa, version="1.4", sha256=None, size=None):
    return {
        "format": 1,
        "version": version,
        "date": "2026-12-14",
        "notes": "Fixes.",
        "files": [{
            "name": ipa.name,
            "kind": "ios-ipa",
            "size": ipa.stat().st_size if size is None else size,
            "sha256": hashlib.sha256(ipa.read_bytes()).hexdigest() if sha256 is None else sha256,
        }],
    }


class SidestoreSourceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.folder = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_source_from_signed_manifest(self):
        ipa = make_ipa(self.folder)
        (self.folder / "latest.json").write_text(json.dumps(manifest_for(ipa)), encoding="utf-8")

        source = make_source.build_source(self.folder)

        self.assertEqual(source["identifier"], "local.nexus.ios.source")
        self.assertEqual(
            source["sourceURL"],
            "https://github.com/Un1u6ky/nexus/releases/latest/download/sidestore.json")
        app = source["apps"][0]
        self.assertEqual(app["bundleIdentifier"], "local.nexus.ios")
        entry = app["versions"][0]
        self.assertEqual(entry["version"], "1.4")
        self.assertEqual(entry["buildVersion"], "5")
        self.assertEqual(entry["date"], "2026-12-14")
        self.assertEqual(entry["localizedDescription"], "Fixes.")
        self.assertEqual(
            entry["downloadURL"],
            "https://github.com/Un1u6ky/nexus/releases/download/v1.4/Nexus-1.4.ipa")
        self.assertEqual(entry["size"], ipa.stat().st_size)
        self.assertEqual(entry["sha256"], hashlib.sha256(ipa.read_bytes()).hexdigest())
        self.assertEqual(entry["minOSVersion"], "17.0")
        self.assertEqual(
            [permission["type"] for permission in app["permissions"]],
            ["network", "camera"])
        self.assertEqual(
            app["appPermissions"]["entitlements"],
            ["com.apple.security.application-groups"])
        self.assertEqual(app["appPermissions"]["privacy"], PRIVACY)

    def test_signed_manifest_with_three_part_tag_uses_release_tag_url(self):
        ipa = make_ipa(self.folder, name="Nexus-1.4.ipa", version="1.4")
        (self.folder / "latest.json").write_text(
            json.dumps(manifest_for(ipa, version="1.4.0")), encoding="utf-8")

        source = make_source.build_source(self.folder)

        entry = source["apps"][0]["versions"][0]
        self.assertEqual(entry["version"], "1.4")
        self.assertEqual(
            entry["downloadURL"],
            "https://github.com/Un1u6ky/nexus/releases/download/v1.4.0/Nexus-1.4.ipa")

    def test_source_without_manifest_uses_the_ipa(self):
        make_ipa(self.folder)

        source = make_source.build_source(self.folder, today=datetime.date(2026, 12, 14))

        entry = source["apps"][0]["versions"][0]
        self.assertEqual(entry["date"], "2026-12-14")
        self.assertEqual(entry["localizedDescription"], "Nexus 1.4.")

    def test_manifest_that_does_not_match_the_ipa_is_refused(self):
        ipa = make_ipa(self.folder)
        (self.folder / "latest.json").write_text(
            json.dumps(manifest_for(ipa, sha256="0" * 64)), encoding="utf-8")

        with self.assertRaises(ValueError):
            make_source.build_source(self.folder)

    def test_no_ipa_and_two_ipas_are_refused(self):
        with self.assertRaises(ValueError):
            make_source.build_source(self.folder)
        make_ipa(self.folder)
        make_ipa(self.folder, name="Nexus-1.4-copy.ipa")
        with self.assertRaises(ValueError):
            make_source.build_source(self.folder)


if __name__ == "__main__":
    unittest.main()
