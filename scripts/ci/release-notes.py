#!/usr/bin/env python3
"""Write Markdown release notes from the commit subjects since the previous v* tag.

The desktop application shows these notes in its update window, so they list what
changed for users: CI, test, and chore commits are left out.
"""

import argparse
import re
import subprocess
import sys

SUBJECT = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)]*)\))?(?P<breaking>!)?:\s*(?P<text>.+)$")
HIDDEN = {"ci", "test", "tests", "chore", "build", "style"}
SECTIONS = [("feat", "New"), ("fix", "Fixes"), ("other", "Other changes")]


def git(*arguments: str) -> str:
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout


def previous_tag(tag: str) -> str | None:
    result = subprocess.run(["git", "describe", "--tags", "--abbrev=0", "--match", "v*", f"{tag}^"],
                            capture_output=True, text=True)
    return result.stdout.strip() or None if result.returncode == 0 else None


def notes(tag: str, repository: str) -> str:
    previous = previous_tag(tag)
    revisions = f"{previous}..{tag}" if previous else tag
    groups: dict[str, list[str]] = {key: [] for key, _ in SECTIONS}
    for line in git("log", "--no-merges", "--format=%h %s", revisions).splitlines():
        commit, _, subject = line.partition(" ")
        match = SUBJECT.match(subject)
        kind = match["type"] if match else "other"
        if kind in HIDDEN:
            continue
        text = match["text"] if match else subject
        text = text[:1].upper() + text[1:]
        if match and match["breaking"]:
            text = "**Breaking:** " + text
        groups[kind if kind in groups else "other"].append(f"- {text} ({commit})")

    lines = []
    for key, title in SECTIONS:
        if groups[key]:
            lines += [f"### {title}", "", *groups[key], ""]
    if not lines:
        lines = ["No user-facing changes.", ""]
    if previous:
        lines.append(f"**Full changelog**: https://github.com/{repository}/compare/{previous}...{tag}")
    else:
        lines.append(f"**Full changelog**: https://github.com/{repository}/commits/{tag}")
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag", help="Release tag, for example v0.2.0")
    parser.add_argument("repository", help="GitHub OWNER/REPOSITORY for the changelog link")
    arguments = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+", arguments.repository):
        parser.error("repository must look like OWNER/REPOSITORY")
    sys.stdout.write(notes(arguments.tag, arguments.repository))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
