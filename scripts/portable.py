"""Fetch pinned upstream components for the WinUI and Android hosts.

All generated components (including all third-party code) stay outside the
source tree. This tool never needs a Steam login or a copy of the game.
"""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "runtime"
SOURCES = {
    "lovelysrc.zip": (
        "https://codeload.github.com/ethangreen-dev/lovely-injector/zip/85d4f0426021aea6ceaaa1d6503ba775e9ef54b3",
        "37495a75c2a6a6ffe296ab7a11c1b1a39ae94a5fad1a83c8e6717a6446c5f713"),
    "steamodded.zip": (
        "https://codeload.github.com/Steamodded/smods/zip/af0fdb1eb2c9e191262c128bc88bbc4da991e12d",
        "15f514dce0d4c0920ec3bc159fd707d315aa0aa766f9dc213f4f5736f3c880bc"),
    "silk.zip": (
        "https://codeload.github.com/HuyTheKiller/SilkTouch/zip/a8fbd9c9c9abe16e4aea0f83e04f0d837ff4a333",
        "89d05316cf12e9bec14023033f8185e9e0d74fd681a74f49ab35851212b3e94e"),
    "win.zip": (
        "https://github.com/love2d/love/releases/download/11.5/love-11.5-win64.zip",
        "ba6e56be2685e53c817749c4a5007f51137136fe5a3ab64920508babc2e74369"),
    "love.apk": (
        "https://github.com/love2d/love-android/releases/download/11.5a/love-11.5-android-embed-norecording.apk",
        "dcf71c1b54c5b5a09598ef1e6cf4852ced5e5e612de3d0f30cfdd39b5014e889"),
    "lovesrc.zip": (
        "https://codeload.github.com/love2d/love-android/zip/55feb38fa144f4734c26742389f279fb07d955c0",
        "094b2c9786220e6b2e88ab42bf50815ef30582851d0eca3a5b68c08aa3e96447"),
}


def fetch(cache, name):
    url, expected = SOURCES[name]
    f = cache / name
    if not f.is_file():
        cache.mkdir(parents=True, exist_ok=True)
        partial = f.with_suffix(".partial")
        subprocess.run(["curl", "-fL", "--retry", "4", "--max-time", "600", url, "-o", partial], check=True)
        if hashlib.sha256(partial.read_bytes()).hexdigest() != expected:
            raise ValueError(f"checksum mismatch for {name}")
        partial.replace(f)
    if hashlib.sha256(f.read_bytes()).hexdigest() != expected:
        raise ValueError(f"unexpected cached {name}")
    return f


def fresh_tree(work, folder, archive):
    target = work / folder
    if target.is_dir():
        shutil.rmtree(target)
    with ZipFile(archive) as z:
        z.extractall(target)
    root, = target.iterdir()
    return root


def lovely(cache, build):
    src = fresh_tree(build, "lovely-src", fetch(cache, "lovelysrc.zip"))
    subprocess.run(["git", "apply", "--whitespace=nowarn", RUNTIME / "lovely-ios.patch"], cwd=src, check=True)
    crate = src / "crates/liblovely"
    toml = crate / "Cargo.toml"
    toml.write_text(toml.read_text().replace('["staticlib"]', '["cdylib"]') + '\nlibloading = "0.8.3"\n')
    lock = src / "Cargo.lock"
    lines = lock.read_text().splitlines()
    lines.insert(lines.index('name = "liblovely"') + 4, ' "libloading",')
    lock.write_text("\n".join(lines) + "\n")
    with (crate / "src/lib.rs").open("a", encoding="utf8") as out:
        out.write("\n" + (RUNTIME / "portable/bridge.rs").read_text(encoding="utf8"))
    return src


def cargo(src, target, package, work):
    args = ["cargo"]
    if target == "aarch64-linux-android":
        args += ["ndk", "-t", "arm64-v8a", "-p", "26", "build"]
    else:
        args += ["build", "--target", target]
    args += ["--lib", "--locked", "--release", "-p", package, "--target-dir", work]
    subprocess.run(args, cwd=src, check=True, env=dict(os.environ, RUSTUP_TOOLCHAIN="stable"))
    return work / target / "release"


def bootstrap(dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(dest, "w", compression=ZIP_DEFLATED) as z:
        for filename in ("main.lua", "conf.lua"):
            z.write(RUNTIME / "portable" / filename, filename)


def resources(cache, out, android):
    dest = out / "Assets"
    presets = dest / "Presets"
    presets.mkdir(parents=True, exist_ok=True)
    with ZipFile(presets / "Steamodded.zip", "w", compression=ZIP_DEFLATED) as z, \
            ZipFile(fetch(cache, "steamodded.zip")) as mods:
        for f in mods.infolist():
            if not f.is_dir() and "/.github/" not in f.filename:
                z.writestr(f.filename.split("/", 1)[1], mods.read(f))
    if android:
        shutil.copyfile(fetch(cache, "silk.zip"), presets / "SilkTouch.zip")
    with ZipFile(presets / "CustosPlatform.zip", "w", compression=ZIP_DEFLATED) as z:
        src = RUNTIME / ("Mobile" if android else "Desktop")
        z.write(src / "lovely.toml", "lovely.toml")
        if android:
            z.write(RUNTIME / "portable/impact.lua", "impact.lua")
    bootstrap(dest / "custos.love")
    shutil.copyfile(ROOT / "Assets/Custos.png", dest / "Custos.png")
    shutil.copytree(ROOT / "Notices", dest / "Notices", dirs_exist_ok=True)
def android_runtime(cache, out):
    drawable = out / "res/drawable-nodpi"
    drawable.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / "Assets/Custos.png", drawable / "custos.png")
    native = out / "jniLibs/arm64-v8a"
    native.mkdir(parents=True, exist_ok=True)
    with ZipFile(fetch(cache, "love.apk")) as z:
        for lib in ("liblove.so", "libmpg123.so", "libopenal.so", "libc++_shared.so"):
            (native / lib).write_bytes(z.read("lib/arm64-v8a/" + lib))
    sources = out / "java"
    with ZipFile(fetch(cache, "lovesrc.zip")) as z:
        for path in z.namelist():
            if not path.endswith(".java"):
                continue
            name = path.split("/", 1)[1]
            if not (name.startswith("love/src/jni/SDL2/android-project/app/src/main/java/org/libsdl/app/")
                    or name == "love/src/main/java/org/love2d/android/GameActivity.java"):
                continue
            data = z.read(path).decode()
            if name.endswith("/GameActivity.java"):
                start = data.index("        storagePermissionUnnecessary = false;")
                end = data.index("        super.onCreate(savedInstanceState);", start)
                data = data[:start] + """
        // Custos adaptation. Only the internal non-exported activity supplies
        // this path. No external URI, external storage or permission prompt.
        storagePermissionUnnecessary = true;
        embed = false;
        needToCopyGameInArchive = false;
        gamePath = new File(getFilesDir(), "Runtime/custos.love").getAbsolutePath();

""" + data[end:]
                start = data.index("    @Override\n    protected void onNewIntent")
                end = data.index("    protected void handleIntent", start)
                data = data[:start] + data[end:]
            file = sources / name.split("/src/main/java/")[1]
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(data, encoding="utf8")
    if not (sources / "org/libsdl/app/SDLActivity.java").is_file():
        raise ValueError("SDL activity not found")
    return native


def jni(native):
    ndk = Path(os.environ.get("ANDROID_NDK_HOME") or os.environ["ANDROID_NDK_ROOT"])
    base = next((ndk / "toolchains/llvm/prebuilt").iterdir()) / "bin"
    clang = base / ("clang.exe" if os.name == "nt" else "clang")
    subprocess.run([clang, "--target=aarch64-linux-android26", "-O2", "-fPIC",
                    "-shared", "-Wall", "-Werror", "-Wl,--no-undefined,-z,max-page-size=16384",
                    "-I", ROOT / "core", RUNTIME / "portable/jni.c", "-L", native,
                    "-lcustos_core", "-o", native / "libcustos_jni.so"], check=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("platform", choices=("windows", "android"))
    ap.add_argument("--build", type=Path, default=ROOT / ".build/portable")
    ap.add_argument("--cache", type=Path)
    ap.add_argument("--prepare-only", action="store_true", help="Assemble sources, presets and LÖVE only")
    options = ap.parse_args()
    android = options.platform == "android"
    target = "aarch64-linux-android" if android else "x86_64-pc-windows-msvc"
    build = options.build.resolve()
    out = build / options.platform
    cache = options.cache or build / "downloads"
    out.mkdir(parents=True, exist_ok=True)
    resources(cache, out, android)
    source = lovely(cache, out)
    shutil.copyfile(source / "LICENSE.md", out / "Assets/Notices/Lovely.txt")
    if android:
        native = android_runtime(cache, out)
    else:
        native = out / "Runtime"
        native.mkdir(exist_ok=True)
        with ZipFile(fetch(cache, "win.zip")) as archive:
            for member in archive.namelist():
                filename = Path(member).name
                if filename.endswith(".dll") or filename in ("love.exe", "license.txt"):
                    (native / filename).write_bytes(archive.read(member))
    if not options.prepare_only:
        core = cargo(ROOT, target, "custos-core", build / "target")
        lib = cargo(source, target, "liblovely", build / "lovely-target")
        if android:
            shutil.copyfile(core / "libcustos_core.so", native / "libcustos_core.so")
            shutil.copyfile(lib / "liblovely.so", native / "libcustos_lovely.so")
            jni(native)
        else:
            shutil.copyfile(core / "custos_core.dll", out / "custos_core.dll")
            shutil.copyfile(lib / "lovely.dll", native / "custos_lovely.dll")
            if sys.platform == "win32":
                subprocess.run([sys.executable, ROOT / "tests/portable.py", native,
                                out / "Assets/custos.love", native / "custos_lovely.dll"], check=True)
    print(out)


if __name__ == "__main__":
    main()
