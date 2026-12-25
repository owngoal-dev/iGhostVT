#!/usr/bin/env python3
"""Refuse a built Ghost Remote that carries iGhostVT's part of the code.

Ghost Remote only connects to other devices, so its app has no use for the
local helper, for iGhostVT's texts, or for the private API that iGhostVT's
helpers call. All of that is left out by target membership, `#if` and
Scripts/trim-ghost-remote.py; this looks at the result:

- nothing names iGhostVT but the constants both apps share with other devices;
- no corecrypto SPAKE2+ and no MobileGestalt;
- Ghost Remote's own texts (GhostRemote/EditionText.xcstrings) are there in
  every language the app has.

Usage: check-ghost-remote.py <GhostRemote.app>

Exit 0 when the app is clean, 65 when it is not, 66 when it cannot be read.
"""

import plistlib
import re
import struct
import sys
from pathlib import Path

# What Ghost Remote and iGhostVT say to each other, to a relay and to the
# system's file types, and what a stored key is made from. These must stay as
# they are in both apps.
SHARED = {
    "_ighostvt._tcp",
    "EXPORTER-ighostvt-device-proof",
    "ighostvt",
    "ighostvt-device-key-v1",
    "ighostvt-pair-v1",
    "ighostvt-pairing",
    "ighostvt-pairing-v1",
    "ighostvt relay-first v1",
    "ighostvt-relay",
    "ighostvt-relay-v1",
    "wiki.qaq.ighostvt remote pairing v1",
    "wiki.qaq.ighostvt.relay-config",
}
NAME = re.compile("ighostvt", re.IGNORECASE)
PRIVATE = re.compile(rb"_ccspake_\w+|_ccrng|MobileGestalt|MGCopyAnswer")
MH_MAGIC_64 = b"\xcf\xfa\xed\xfe"
LC_SEGMENT_64 = 0x19
# Where the sources lie, which a debug path in a binary may tell.
ROOT = str(Path(__file__).resolve().parent.parent)


def strings(path):
    """The texts of a property list, a string table or any other file."""
    data = path.read_bytes()
    if path.suffix in {".plist", ".strings", ".stringsdict"}:
        found = []
        items = [plistlib.loads(data)]
        while items:
            item = items.pop()
            if isinstance(item, dict):
                items += [*item.keys(), *item.values()]
            elif isinstance(item, list):
                items += item
            elif isinstance(item, str):
                found.append(item)
        return found
    return [run.decode() for run in re.findall(rb"[\x20-\x7e]{4,}", loaded(data))]


def loaded(data):
    """A binary without its symbol table, whose names of functions and object files are nobody's text."""
    if data[:4] != MH_MAGIC_64:
        return data
    end = len(data)
    offset = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, offset)
        if command == LC_SEGMENT_64 and data[offset + 8:offset + 24].rstrip(b"\0") == b"__LINKEDIT":
            end = struct.unpack_from("<Q", data, offset + 40)[0]
        offset += size
    return data[:end]


def main(argv):
    app = Path(argv[1]) if len(argv) == 2 else None
    if app is None or not (app / "Info.plist").is_file():
        print(__doc__, file=sys.stderr)
        return 66

    problems = []
    for path in sorted(path for path in app.rglob("*") if path.is_file()):
        relative = path.relative_to(app)
        # The licenses begin with the project's own.
        if relative.name == "Licenses.json" or "_CodeSignature" in relative.parts:
            continue
        for text in strings(path):
            if NAME.search(text) and text not in SHARED and not text.startswith(ROOT):
                problems.append(f"{relative} names iGhostVT: {text[:160]}")
        for name in sorted(set(PRIVATE.findall(path.read_bytes()))):
            problems.append(f"{relative} uses private API: {name.decode()}")

    tables = {folder.name: folder / "EditionText.strings" for folder in app.glob("*.lproj") if (folder / "Localizable.strings").is_file()}
    counts = {name: len(plistlib.loads(table.read_bytes())) if table.is_file() else 0 for name, table in tables.items()}
    for name, count in sorted(counts.items()):
        if count == 0 or count < max(counts.values()):
            problems.append(f"{name} has {count} of Ghost Remote's own texts")
    if not counts:
        problems.append("there are no texts")

    if problems:
        print(f"error: {len(problems)} problem(s) in {app}:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        return 65
    print(f"ok: {app.name} carries only its own part ({len(counts)} languages)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
