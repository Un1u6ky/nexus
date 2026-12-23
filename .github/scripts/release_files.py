#!/usr/bin/env python3
"""Collects the release artifacts of one run, writes SHA256SUMS, and verifies them.

    release_files.py collect --artifacts DIR --out DIR --app-version 1.3 --package-version 1.3.0
    release_files.py checksums --dir DIR --app-version 1.3 --package-version 1.3.0
    release_files.py check --dir DIR --app-version 1.3 --package-version 1.3.0
"""

import argparse
import hashlib
import pathlib
import re
import shutil
import sys

SHA_NAME = "SHA256SUMS"
LICENSES = ("android", "ios", "linux", "linux-appimage", "macos", "windows")
SIGNED_FILES = ("latest.json", "latest.json.sig", "sidestore.json")
SHA_LINE = re.compile(r"^([0-9a-f]{64})  ([^/\n]+)$")


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    raise SystemExit(1)


def build_files(app_version, package_version):
    return {
        f"Nexus-{app_version}-x86_64.AppImage",
        f"Nexus-{app_version}.apk",
        f"Nexus-{app_version}.dmg",
        f"Nexus-{app_version}.ipa",
        f"Nexus-{app_version}.pkg",
        f"Nexus-{package_version}-Portable.exe",
        f"Nexus-{package_version}-Setup.exe",
        f"nexus-{package_version}-1-x86_64.pkg.tar.zst",
        f"nexus-{package_version}-1.x86_64.rpm",
        f"nexus_{package_version}-1_amd64.deb",
    }


def final_files(app_version, package_version):
    names = build_files(app_version, package_version)
    names |= {f"THIRD-PARTY-LICENSES-{name}.txt" for name in LICENSES}
    names |= set(SIGNED_FILES)
    names.add(SHA_NAME)
    return names


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def regular_files(folder):
    return sorted(path for path in folder.iterdir() if path.is_file())


def check_set(folder, app_version, package_version, include_sha=True):
    expected = final_files(app_version, package_version)
    if not include_sha:
        expected.discard(SHA_NAME)
    seen = {}
    for path in folder.iterdir():
        if path.is_dir():
            fail(f"Unexpected directory in release folder: {path.name}")
        seen[path.name] = path
    missing = sorted(expected - set(seen))
    extra = sorted(set(seen) - expected)
    if missing:
        fail("Missing release files: " + ", ".join(missing))
    if extra:
        fail("Unexpected release files: " + ", ".join(extra))
    return seen


def write_checksums(folder, app_version, package_version):
    files = check_set(folder, app_version, package_version, include_sha=False)
    names = sorted(files)
    lines = []
    for name in names:
        path = files[name]
        if not path.is_file():
            fail(f"{name} is not a regular file")
        lines.append(f"{sha256_file(path)}  {name}\n")
    (folder / SHA_NAME).write_text("".join(lines), encoding="utf-8")
    print(f"Wrote {SHA_NAME} for {len(lines)} files")


def check_checksums(folder, app_version, package_version):
    files = check_set(folder, app_version, package_version)
    sha_path = files[SHA_NAME]
    raw = sha_path.read_text(encoding="utf-8")
    if not raw.endswith("\n"):
        fail(f"{SHA_NAME} does not end with a newline")
    lines = raw.splitlines()
    entries = []
    for number, line in enumerate(lines, 1):
        match = SHA_LINE.fullmatch(line)
        if not match:
            fail(f"{SHA_NAME}:{number}: expected '<sha256>  <filename>'")
        digest, name = match.groups()
        if name == SHA_NAME:
            fail(f"{SHA_NAME} must not list itself")
        entries.append((digest, name))
    names = [name for _, name in entries]
    if len(names) != len(set(names)):
        fail(f"{SHA_NAME} lists a file more than once")
    expected_names = sorted(name for name in files if name != SHA_NAME)
    if names != sorted(names):
        fail(f"{SHA_NAME} is not sorted in deterministic byte order")
    if names != expected_names:
        missing = sorted(set(expected_names) - set(names))
        extra = sorted(set(names) - set(expected_names))
        fail(f"{SHA_NAME} does not match the release folder; missing={missing} extra={extra}")
    for digest, name in entries:
        if sha256_file(files[name]) != digest:
            fail(f"SHA-256 mismatch for {name}")
    print(f"Verified {SHA_NAME} and {len(entries)} files")


def collect(args):
    artifacts = pathlib.Path(args.artifacts)
    out = pathlib.Path(args.out)
    if not artifacts.is_dir():
        fail(f"Artifacts folder does not exist: {artifacts}")
    expected = build_files(args.app_version, args.package_version)
    allowed_extra = {f"Nexus-{args.app_version}.app.zip"}
    found = {}
    unexpected = []
    for path in sorted(artifacts.rglob("*")):
        if not path.is_file():
            continue
        name = path.name
        if name in expected:
            if name in found:
                fail(f"Duplicate build artifact: {name}")
            found[name] = path
        elif name not in allowed_extra:
            unexpected.append(str(path.relative_to(artifacts)))
    if unexpected:
        fail("Unexpected files in build artifacts: " + ", ".join(unexpected))
    missing = sorted(expected - set(found))
    if missing:
        fail("Missing build artifacts: " + ", ".join(missing))
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        fail(f"Release output folder is not empty: {out}")
    for name in sorted(expected):
        source = found[name]
        if source.stat().st_size == 0:
            fail(f"Build artifact is empty: {name}")
        shutil.copyfile(source, out / name)
        print(f"Collected {name} ({source.stat().st_size} bytes)")


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    p_collect = sub.add_parser("collect")
    p_collect.add_argument("--artifacts", required=True)
    p_collect.add_argument("--out", required=True)
    p_collect.add_argument("--app-version", required=True)
    p_collect.add_argument("--package-version", required=True)
    for name in ("checksums", "check"):
        p = sub.add_parser(name)
        p.add_argument("--dir", required=True)
        p.add_argument("--app-version", required=True)
        p.add_argument("--package-version", required=True)
    args = parser.parse_args()

    if args.command == "collect":
        collect(args)
    elif args.command == "checksums":
        write_checksums(pathlib.Path(args.dir), args.app_version, args.package_version)
    elif args.command == "check":
        check_checksums(pathlib.Path(args.dir), args.app_version, args.package_version)


if __name__ == "__main__":
    main()
