#!/usr/bin/env python3
"""Remove reproducible local build products, preserving test evidence and distributions."""
import argparse
from pathlib import Path
import shutil

parser = argparse.ArgumentParser()
parser.add_argument("--apply", action="store_true", help="remove the displayed directories")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
for relative in ["target", ".build/xcode-macosx", ".build/xcode-iphoneos",
                 ".build/lovely10/target", ".build/libraries-iphoneos", ".build/libraries-iphonesimulator",
                 ".build/xcode-iphonesimulator", ".build/v2-uitest", ".build/products"]:
    folder = root / relative
    if folder.is_dir() and not folder.is_symlink():
        print(relative)
        if args.apply:
            shutil.rmtree(folder)
