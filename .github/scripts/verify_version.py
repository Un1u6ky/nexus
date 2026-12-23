#!/usr/bin/env python3
"""Checks that a release tag matches every version of Nexus in the checkout.

    python3 .github/scripts/verify_version.py v1.3 [--github-output "$GITHUB_OUTPUT"]

Prints the tag version, the app version used by macOS, Linux, Android, and iOS,
and the three-part package version used by Windows and the Linux packages.
"""

import argparse
import json
import pathlib
import plistlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[2]
TAG_RE = re.compile(r"^v([0-9]+(?:\.[0-9]+){1,2})$")


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    raise SystemExit(1)


def normalize(text):
    text = text.strip()
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", text):
        fail(f"Not a dotted version: {text!r}")
    parts = [int(part) for part in text.split(".")]
    while len(parts) > 2 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def read_text(relative):
    path = ROOT / relative
    if not path.is_file():
        fail(f"Missing version source: {relative}")
    return path.read_text(encoding="utf-8")


def read_regex(relative, pattern, description):
    match = re.search(pattern, read_text(relative), re.MULTILINE | re.DOTALL)
    if not match:
        fail(f"Cannot read {description} from {relative}")
    return match.group(1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("tag", help="release tag such as v1.3 or v1.3.0")
    parser.add_argument("--github-output", help="append key=value outputs to this file")
    args = parser.parse_args()

    match = TAG_RE.fullmatch(args.tag)
    if not match:
        fail(f"Release tags must look like v1.3 or v1.3.0, got {args.tag!r}")
    tag_version = match.group(1)
    tag_norm = normalize(tag_version)

    app_versions = {
        "macos": str(plistlib.loads((ROOT / "nexus-macos/App/Info.plist").read_bytes())["CFBundleShortVersionString"]),
        "linux": read_regex("nexus-linux/CMakeLists.txt", r"project\(\s*Nexus\s+VERSION\s+([0-9.]+)", "the Linux app version"),
        "android": read_regex("nexus-android/nexus-app/build.gradle.kts", r'val\s+nexusVersionName\s*=\s*"([0-9.]+)"', "the Android app version"),
    }

    ios_versions = set(re.findall(r"MARKETING_VERSION\s*=\s*([0-9.]+);", read_text("nexus-ios/Nexus.xcodeproj/project.pbxproj")))
    if len(ios_versions) != 1:
        fail(f"Expected one MARKETING_VERSION in the iOS project, found {sorted(ios_versions)}")
    app_versions["ios"] = ios_versions.pop()

    if len(set(app_versions.values())) != 1:
        fail("App versions differ: " + ", ".join(f"{key}={value}" for key, value in sorted(app_versions.items())))
    app_version = next(iter(app_versions.values()))
    if normalize(app_version) != tag_norm:
        fail(f"Tag {args.tag} does not match app version {app_version}")

    package_versions = {
        "cargo": read_regex("Cargo.toml", r'^\[workspace\.package\].*?^version\s*=\s*"([^"]+)"', "the Cargo workspace version"),
        "windows": (lambda root: root.findtext(".//Version"))(ET.fromstring(read_text("nexus-windows/Directory.Build.props"))),
    }
    if not package_versions["windows"]:
        fail("Cannot read <Version> from nexus-windows/Directory.Build.props")
    package_versions = {key: value.strip() for key, value in package_versions.items()}
    if len(set(package_versions.values())) != 1:
        fail("Package versions differ: " + ", ".join(f"{key}={value}" for key, value in sorted(package_versions.items())))
    package_source = next(iter(package_versions.values()))
    if normalize(package_source) != tag_norm:
        fail(f"Tag {args.tag} does not match package version {package_source}")
    package_parts = [int(part) for part in package_source.split(".")]
    while len(package_parts) < 3:
        package_parts.append(0)
    package_version = ".".join(str(part) for part in package_parts)

    outputs = {
        "version": tag_version,
        "app_version": app_version,
        "package_version": package_version,
    }
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as handle:
            for key, value in outputs.items():
                handle.write(f"{key}={value}\n")
    print(json.dumps(outputs, ensure_ascii=False))


if __name__ == "__main__":
    main()
