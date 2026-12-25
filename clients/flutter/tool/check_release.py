"""Checks that pubspec.yaml holds a version that can follow the published ones.

Prints version=<version>. Needs the tags of the repository.
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PUBSPEC = "clients/flutter/pubspec.yaml"
TAG = "flutter-v"


def read(text: str) -> tuple[str, tuple[int, ...], int]:
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", text, re.M)
    if not match:
        sys.exit(f"{PUBSPEC}: the version must look like 1.2.3+4")
    return match[1], tuple(map(int, match[1].split("."))), int(match[2])


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def main() -> None:
    version, number, build = read((ROOT / PUBSPEC).read_text(encoding="utf-8"))
    notes = (ROOT / "clients/flutter/release_notes.md").read_bytes().strip()
    if not 0 < len(notes) <= 8000:
        sys.exit("release_notes.md must hold 1 to 8000 bytes")
    # Split APKs add 1000 for each processor to the build number.
    if build >= 1000:
        sys.exit("the build number must stay below 1000")
    # Pull requests are checked too, also those that do not raise the version.
    trial = "--trial" in sys.argv[1:]
    for tag in git("tag", "--list", TAG + "*").split():
        _, other, other_build = read(git("show", f"{tag}:{PUBSPEC}"))
        if not trial and (number <= other or build <= other_build):
            sys.exit(f"{version}+{build} does not follow {tag} (build {other_build}): raise both numbers")
    print(f"version={version}")


if __name__ == "__main__":
    main()
