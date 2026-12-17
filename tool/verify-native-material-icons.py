#!/usr/bin/env python3
"""Verify byte-identical SDK font and mapping in a native build."""
import argparse
from pathlib import Path
import zipfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("source", type=Path)
parser.add_argument("package", type=Path, help="APK or bundled material-icons directory")
args = parser.parse_args()
names = ("MaterialIcons-Regular.otf", "glyphs.json", "LICENSE.txt", "NOTICE.txt")


def verify(read):
    for name in names:
        original = (args.source / name).read_bytes()
        if not original or read(name) != original:
            parser.error(f"Missing or modified SDK asset: {name}")


if args.package.suffix == ".apk":
    with zipfile.ZipFile(args.package) as archive:
        verify(lambda name: archive.read("assets/material-icons/" + name))
else:
    verify(lambda name: (args.package / name).read_bytes())
print(f"Verified original Flutter Material icons in {args.package}")
