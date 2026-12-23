#!/usr/bin/env python3
"""Writes the third-party license lists that go next to a Nexus release, one per system.

    python3 assets/licenses/third_party.py <output folder> [--appimage <folder>]

Each list has the Rust crates that system's core library links (from Cargo.lock, through
cargo metadata for that system's targets) with the license files those crates ship, then the
other components that build carries, from the files in assets/licenses/extra/<name>/.
Run it from a checkout whose crate sources are downloaded (cargo fetch).

The AppImage list also needs the Debian copyright files linuxdeploy puts into the AppImage:
--appimage takes the folder an extracted AppImage left (the one holding usr/share/doc), from
`./Nexus-<version>-x86_64.AppImage --appimage-extract` on Linux. Without it that list is skipped.
"""

import hashlib
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXTRA = pathlib.Path(__file__).resolve().parent / "extra"

# Output name, the targets the core is built for there, the extra notice folders, and what it covers.
LISTS = [
    ("macos", ["aarch64-apple-darwin", "x86_64-apple-darwin"], ["macos"], "Nexus for macOS (universal Nexus-<version>.dmg and Nexus-<version>.pkg)"),
    ("ios", ["aarch64-apple-ios"], [], "Nexus for iPhone (Nexus-<version>.ipa)"),
    ("windows", ["x86_64-pc-windows-msvc"], ["windows"], "Nexus for Windows (Nexus-<version>-Setup.exe, Nexus-<version>-Portable.exe)"),
    ("android", ["aarch64-linux-android", "x86_64-linux-android"], ["android"], "Nexus for Android (Nexus-<version>.apk)"),
    ("linux", ["x86_64-unknown-linux-gnu"], [], "Nexus for Linux as a .deb, .rpm, or Arch package; these use the system's own libraries"),
    ("linux-appimage", ["x86_64-unknown-linux-gnu"], ["linux-appimage"], "Nexus for Linux as an AppImage, with the libraries it carries"),
]

LICENSE_FILE = re.compile(r"^(licen[cs]e|copying|notice|copyright|unlicense)([-._].*)?$", re.IGNORECASE)
RULE = "=" * 78
LINE = "-" * 78


def crates(target):
    """The crates nexus-ffi links on this target, without build-only and dev-only ones."""
    meta = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target],
        cwd=ROOT, check=True, capture_output=True, text=True).stdout)
    packages = {p["id"]: p for p in meta["packages"]}
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    start = next(p["id"] for p in meta["packages"] if p["name"] == "nexus-ffi")
    seen, stack = set(), [start]
    while stack:
        node = nodes[stack.pop()]
        for dep in node["deps"]:
            if any(kind["kind"] is None for kind in dep["dep_kinds"]) and dep["pkg"] not in seen:
                seen.add(dep["pkg"])
                stack.append(dep["pkg"])
    members = set(meta["workspace_members"])
    return [packages[i] for i in seen if i not in members]


def read(path):
    return path.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n").strip()


def license_texts(package):
    folder = pathlib.Path(package["manifest_path"]).parent
    files = sorted(f for f in folder.iterdir() if f.is_file() and LICENSE_FILE.match(f.name))
    return [(f.name, read(f)) for f in files]


def extra_license_texts(package):
    """A crate without a license file can name its notice by crate name under extra/rust."""
    path = EXTRA / "rust" / f"{package['name']}.txt"
    if path.is_file():
        return [(f"assets/licenses/extra/rust/{path.name}", read(path))]
    return []


def section(title, text):
    """A notice file: its first line is the heading, the rest is the text as the component ships it."""
    return ["", LINE, title, LINE, "", text]


def rust_part(name, targets):
    found = {}
    for target in targets:
        for package in crates(target):
            found[(package["name"], package["version"])] = package
    packages = [found[key] for key in sorted(found)]

    # The same text (an Apache-2.0 file, say) is written once, with every crate that ships it.
    texts, missing = {}, []
    for package in packages:
        files = license_texts(package) or extra_license_texts(package)
        if not files:
            # A crate published without its files (asn1-rs-impl) shares them with a crate of the same repository.
            for other in packages:
                if other is not package and other.get("repository") and other.get("repository") == package.get("repository"):
                    files = [(f"{file_name} of {other['name']}, same repository", text) for file_name, text in license_texts(other)]
                    if not files:
                        files = [(f"{file_name} of {other['name']}, same repository", text) for file_name, text in extra_license_texts(other)]
                    if files:
                        break
        if not files:
            missing.append(package)
        for file_name, text in files:
            key = hashlib.sha256(text.encode()).hexdigest()
            texts.setdefault(key, (text, []))[1].append(f"{package['name']} {package['version']} ({file_name})")
    if missing:
        names = ", ".join(f"{p['name']} {p['version']}" for p in missing)
        sys.exit(f"{name}: no license file in {names}. Add its notice to assets/licenses/extra/rust/<crate>.txt.")

    head = ["", RULE, f"Rust crates in the Nexus core ({len(packages)})", RULE, ""]
    width = max(len(f"{p['name']} {p['version']}") for p in packages)
    for p in packages:
        head.append(f"{p['name']} {p['version']}".ljust(width) + f"  {p.get('license') or 'see its license file'}")
    body = ["", RULE, "License texts of the Rust crates", RULE]
    for text, users in sorted(texts.values(), key=lambda item: item[1][0]):
        body += section("Used by: " + ", ".join(users), text)
    return head, body


def appimage_part(docs):
    """The Debian copyright file of each package linuxdeploy bundled, then the common license texts they name."""
    copyrights = sorted(docs.glob("usr/share/doc/*/copyright"))
    if not copyrights:
        sys.exit(f"--appimage: no usr/share/doc/*/copyright under {docs}.")
    out = ["", RULE, f"Libraries in the AppImage ({len(copyrights) + 3} Debian packages, from Ubuntu 24.04)", RULE, ""]
    out += [f"  {c.parent.name}" for c in copyrights] + ["  libva2, libva-drm2, libva-x11-2 (in usr/lib/fallback)"]
    out += ["", "Where a copyright file below names /usr/share/common-licenses/<name>, that text is at the end of this file."]
    for c in copyrights:
        out += section(f"Debian package {c.parent.name}: /usr/share/doc/{c.parent.name}/copyright", read(c))
    return out


def extras(folder):
    out = []
    for path in sorted((EXTRA / folder).glob("*.txt")):
        title, _, text = read(path).partition("\n")
        out += section(title, text.strip())
    return out


def common_licenses():
    out = ["", RULE, "Common license texts (/usr/share/common-licenses)", RULE]
    for path in sorted((EXTRA / "common-licenses").glob("*.txt")):
        out += section(path.stem, read(path))
    return out


def build(name, targets, folders, covers, docs):
    out = [
        "Third-party licenses / Сторонние лицензии",
        "",
        covers,
        "Nexus itself is licensed under GPL-3.0-or-later (LICENSE). This file lists the code of others",
        "that this build carries, and the license of each. / Сам Nexus распространяется по лицензии",
        "GPL-3.0-or-later (LICENSE). Здесь перечислен чужой код, который входит в эту сборку, и его лицензии.",
    ]
    head, body = rust_part(name, targets)
    out += head
    if name == "linux-appimage":
        out += appimage_part(docs)
    for folder in folders:
        out += ["", RULE] + extras(folder)[2:]
    out += body
    if name == "linux-appimage":
        out += common_licenses()
    return "\n".join(out) + "\n"


def main():
    args = sys.argv[1:]
    docs = None
    if "--appimage" in args:
        at = args.index("--appimage")
        docs = pathlib.Path(args[at + 1])
        del args[at:at + 2]
    if len(args) != 1:
        sys.exit(__doc__.strip())
    folder = pathlib.Path(args[0])
    folder.mkdir(parents=True, exist_ok=True)
    for name, targets, folders, covers in LISTS:
        if name == "linux-appimage" and docs is None:
            print("Skipped the AppImage list: pass --appimage <extracted AppImage folder>.", file=sys.stderr)
            continue
        path = folder / f"THIRD-PARTY-LICENSES-{name}.txt"
        path.write_text(build(name, targets, folders, covers, docs), encoding="utf-8")
        print(path)


if __name__ == "__main__":
    main()
