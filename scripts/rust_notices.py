"""Refresh sorted third-party attributions after changing either Cargo.lock."""
import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
import subprocess

from portable import ROOT, lovely


def run(src, *args):
    return subprocess.check_output(["cargo", *args], cwd=src, encoding="utf8",
                                   env=dict(os.environ, RUSTUP_TOOLCHAIN="stable"))


def packages(src, crate):
    entries = json.loads(run(src, "metadata", "--locked", "--format-version=1"))["packages"]
    wanted = set()
    for target in ("aarch64-apple-ios", "aarch64-apple-darwin", "aarch64-linux-android", "x86_64-pc-windows-msvc"):
        tree = run(src, "tree", "--locked", "-p", crate, "--target", target,
                   "--edges", "normal", "--prefix", "none", "--format", "{p}")
        wanted.update(tuple(row.split()[:2]) for row in tree.splitlines())
    return {package["id"]: package for package in entries
            if package["source"] and (package["name"], "v" + package["version"]) in wanted}


def generate(work, cache):
    dependencies = packages(ROOT, "custos-core")
    dependencies.update(packages(lovely(cache, work), "liblovely"))
    sections = defaultdict(set)
    out = ["Rust libraries used in Custos and its Lovely builds",
           "This list covers all four targets. Versions and features vary by target.",
           "Source archives are available from https://crates.io/crates/<name>/<version>.",
           "See Cargo.lock for checksums and Notices/steamwire-LICENSE.txt for steamwire.", ""]
    for package in sorted(dependencies.values(), key=lambda p: (p["name"], p["version"])):
        name = package["name"]
        label = name + " " + package["version"]
        out.append(label + " | " + (package["license"] or "see license file"))
        if name == "steamwire":
            continue
        root = Path(package["manifest_path"]).parent
        for path in sorted(root.iterdir()):
            if path.is_file() and path.name.upper().startswith(("LICENSE", "COPYING", "UNLICENSE", "NOTICE")):
                text = path.read_text(encoding="utf-8-sig")
                text = "\n".join(line.rstrip() for line in text.splitlines()).strip()
                if text:
                    sections[text].add(label)
    for content, names in sections.items():
        out.extend(["", "-" * 76, ", ".join(sorted(names)), "", content])
    path = ROOT / "Notices/Rust.txt"
    path.write_text("\n".join(out) + "\n", encoding="utf8", newline="\n")
    print(f"{len(dependencies)} packages, {len(sections)} unique notices, {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, default=ROOT / ".build/portable")
    parser.add_argument("--cache", type=Path)
    options = parser.parse_args()
    generate(options.build.resolve() / "notices", options.cache or options.build.resolve() / "downloads")
