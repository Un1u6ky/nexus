#!/usr/bin/env python3
"""Writes the release notes files from CHANGELOG.md for a release version.

    python3 .github/scripts/release_notes.py --version 1.3 \
        --notes-file build/notes.txt --body-file build/release-body.md

The notes file is the bilingual plain text kept in latest.json. The body is the
Markdown for the GitHub Release and keeps the changelog formatting.
"""

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
HEADING_RE = re.compile(r"^###\s+([0-9]+(?:\.[0-9]+)+)(?:\s+—.*)?\s*$")


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    raise SystemExit(1)


def normalize(text):
    parts = [int(part) for part in text.split(".")]
    while len(parts) > 2 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def changelog_sections():
    lines = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8").splitlines()
    sections = {}
    current = None
    for line in lines:
        stripped = line.strip()
        if stripped in ("## Русский", "## English"):
            current = stripped[3:]
            sections[current] = []
        elif current:
            sections[current].append(line)
    if set(sections) != {"Русский", "English"}:
        fail("CHANGELOG.md must have ## Русский and ## English sections")
    return sections


def version_body(lines, version):
    wanted = normalize(version)
    start = None
    for index, line in enumerate(lines):
        match = HEADING_RE.match(line.strip())
        if match and normalize(match.group(1)) == wanted:
            start = index + 1
            break
    if start is None:
        return None
    body = []
    for line in lines[start:]:
        if line.startswith("### ") or line.startswith("## "):
            break
        body.append(line.rstrip())
    while body and not body[0].strip():
        body.pop(0)
    while body and not body[-1].strip():
        body.pop()
    if not body:
        fail(f"The {version} changelog entry is empty")
    return "\n".join(body)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", required=True)
    parser.add_argument("--notes-file", required=True)
    parser.add_argument("--body-file", required=True)
    args = parser.parse_args()

    sections = changelog_sections()
    bodies = {}
    for language in ("Русский", "English"):
        body = version_body(sections[language], args.version)
        if body is None:
            fail(f"CHANGELOG.md has no ### {args.version} entry in the {language} section")
        bodies[language] = body

    notes = (
        "Русский\n\n" + bodies["Русский"].replace("**", "") + "\n\n"
        "English\n\n" + bodies["English"].replace("**", "") + "\n"
    )
    body = "## Русский\n\n" + bodies["Русский"] + "\n\n## English\n\n" + bodies["English"] + "\n"

    notes_path = pathlib.Path(args.notes_file)
    body_path = pathlib.Path(args.body_file)
    notes_path.parent.mkdir(parents=True, exist_ok=True)
    body_path.parent.mkdir(parents=True, exist_ok=True)
    notes_path.write_text(notes, encoding="utf-8")
    body_path.write_text(body, encoding="utf-8")
    print(f"Wrote {notes_path} and {body_path}")


if __name__ == "__main__":
    main()
