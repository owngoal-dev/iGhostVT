#!/usr/bin/env python3
"""Leave out of a built Ghost Remote what only iGhostVT uses.

Ghost Remote only connects to other devices. It shares iGhostVT's string
catalog and Ghostty's resources, and never uses two parts of them:

- Catalog entries that name iGhostVT: Ghost Remote words those itself, in
  `GhostRemote/EditionText.swift`. An entry that is iGhostVT's alone without
  naming it can say `iGhostVT only` in its comment.
- Ghostty's shell integration, which is for shells started on the device.

The GhostRemote target's Trim Resources build phase runs this.

Usage: trim-ghost-remote.py <Localizable.xcstrings> <GhostRemote.app>
"""

import json
import plistlib
import shutil
import sys
from pathlib import Path


def trim_strings(catalog, app):
    entries = json.loads(catalog.read_text(encoding="utf-8"))["strings"]
    unused = {
        key for key, entry in entries.items()
        if "iGhostVT" in key or "iGhostVT only" in entry.get("comment", "")
    }
    tables = sorted(app.glob("*.lproj/Localizable.strings"))
    if not tables:
        sys.exit(f"error: {app} has no Localizable.strings")
    for table in tables:
        strings = plistlib.loads(table.read_bytes())
        kept = {key: value for key, value in strings.items() if key not in unused}
        table.write_bytes(plistlib.dumps(kept, fmt=plistlib.FMT_BINARY))
    return len(unused)


def trim_shell_integration(app):
    bundle = app / "GhosttyKit_GhosttyTerminal.bundle"
    if not (bundle / "Ghostty").is_dir():
        sys.exit(f"error: {bundle} has no Ghostty resources")
    if "CFBundleExecutable" in plistlib.loads((bundle / "Info.plist").read_bytes()):
        sys.exit(f"error: {bundle} has code, so its signature cannot be dropped")
    shutil.rmtree(bundle / "Ghostty/shell-integration", ignore_errors=True)
    # The app's own signature covers the files that are left.
    shutil.rmtree(bundle / "_CodeSignature", ignore_errors=True)


def main(argv):
    if len(argv) != 3:
        sys.exit(__doc__)
    catalog, app = Path(argv[1]), Path(argv[2])
    count = trim_strings(catalog, app)
    trim_shell_integration(app)
    print(f"left out {count} iGhostVT texts and Ghostty's shell integration")


if __name__ == "__main__":
    main(sys.argv)
