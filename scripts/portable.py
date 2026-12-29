"""Fetch pinned upstream components for the WinUI and Android hosts.

All generated components (including all third-party code) stay outside the
source tree. This tool never needs a Steam login or a copy of the game.
"""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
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
    "love115.zip": (
        "https://codeload.github.com/love2d/love/zip/6eb8d546736d5915a8b5af30b2cf33456dfdcb1a",
        "21634b85e02d4b616648a1b5d501c3188fb88f345a815d56a944d8b350f00a46"),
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
    # A build underneath the Custos checkout must not inherit its git root.
    # Otherwise git apply silently skips paths outside this subdirectory.
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(src.parent.resolve()))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    subprocess.run(["git", "apply", "--whitespace=nowarn", RUNTIME / "lovely-ios.patch"],
                   cwd=src, env=env, check=True)
    if 'members = ["crates/liblovely", "crates/lovely-core"]' not in (src / "Cargo.toml").read_text():
        raise ValueError("Expected Lovely workspace patch was not applied")
    crate = src / "crates/liblovely"
    toml = crate / "Cargo.toml"
    toml.write_text(toml.read_text().replace('["staticlib"]', '["cdylib"]') + '\nlibloading = "0.8.3"\n')
    lock = src / "Cargo.lock"
    lines = lock.read_text().splitlines()
    lines.insert(lines.index('name = "liblovely"') + 4, ' "libloading",')
    lock.write_text("\n".join(lines) + "\n")
    with (crate / "src/lib.rs").open("a", encoding="utf8") as out:
        out.write("\n" + (RUNTIME / "portable/bridge.rs").read_text(encoding="utf8"))
    logger = src / "crates/lovely-core/src/log.rs"
    log_text = logger.read_text(encoding="utf8")
    log_text = log_text.replace("let log_path = log_dir.join(log_name);",
        'let log_path = std::env::var_os("CUSTOS_RUN_LOG").map(std::path::PathBuf::from)'
        '.unwrap_or_else(|| log_dir.join(log_name));')
    log_text = log_text.replace("File::create(&log_path)",
        "File::options().create(true).append(true).open(&log_path)")
    logger.write_text(log_text, encoding="utf8")
    return src


def cargo(src, target, package, work):
    args = ["cargo"]
    if target == "aarch64-linux-android":
        args += ["ndk", "-t", "arm64-v8a", "--platform", "26", "build"]
    else:
        args += ["build", "--target", target]
    args += ["--lib", "--locked", "--release", "-p", package, "--target-dir", work]
    env = dict(os.environ, RUSTUP_TOOLCHAIN="stable")
    if target == "aarch64-linux-android":
        key = "CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS"
        env[key] = env.get(key, "") + " -C link-arg=-Wl,-z,max-page-size=16384"
    elif target == "x86_64-pc-windows-msvc":
        # The standalone launcher and its LÖVE child load different Rust
        # DLLs. Neither may rely on a developer machine's VCRUNTIME140.dll.
        key = "CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS"
        env[key] = env.get(key, "") + " -C target-feature=+crt-static"
    subprocess.run(args, cwd=src, check=True, env=env)
    return work / target / "release"


def bootstrap(dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(dest, "w", compression=ZIP_DEFLATED) as z:
        z.writestr("main.lua", (RUNTIME / "quit.lua").read_bytes() + b"\n" +
                   (RUNTIME / "portable/main.lua").read_bytes())
        z.write(RUNTIME / "portable/conf.lua", "conf.lua")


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
    notices = dest / "Notices"
    if notices.is_dir():
        shutil.rmtree(notices)
    shutil.copytree(ROOT / "Notices", notices,
                    ignore=shutil.ignore_patterns("Windows" if android else "Android"))


def build_android_love(cache, out, native):
    # The 11.5a APK libraries predate 16 KB Android devices. Rebuild the
    # exact release plus its pinned LÖVE submodule for current phones.
    ndk = Path(os.environ.get("ANDROID_NDK_HOME") or os.environ["ANDROID_NDK_ROOT"])
    make = ndk / ("ndk-build.cmd" if os.name == "nt" else "ndk-build")
    work = out.parent / "love-ndk"
    work.mkdir(parents=True, exist_ok=True)
    jni = work / "jni"
    if not (jni / "love/Android.mk").exists():
        if jni.is_dir():
            shutil.rmtree(jni)
        android = fresh_tree(work, "android-src", fetch(cache, "lovesrc.zip"))
        library = fresh_tree(work, "love-src", fetch(cache, "love115.zip"))
        shutil.move(android / "love/src/jni", jni)
        if (jni / "love").exists():
            (jni / "love").rmdir()
        shutil.move(library, jni / "love")
    # NDK r28+ removes ALooper_pollAll. SDL polls here with a zero timeout.
    sensor = jni / "SDL2/src/sensor/android/SDL_androidsensor.c"
    mixer = jni / "libmodplug-0.8.8.4/src/fastmix.cpp"
    for file, before, after in (
        (sensor, b"ALooper_pollAll(0,", b"ALooper_pollOnce(0,"),
        (mixer, b"register MODCHANNEL", b"MODCHANNEL"),
    ):
        data = file.read_bytes()
        if before in data:
            file.write_bytes(data.replace(before, after))
        elif after not in data:
            raise ValueError(f"Unexpected upstream source: {file.name}")
    # Cargo and Android builds target API 26+ and NDK r28+. Supply the two
    # feature checks directly without invoking upstream's shell probes.
    (jni / "Android.mk").write_text("LOVE_JNI_DIR := $(call my-dir)\n"
        "IS_NDK_R17 := yes\nIS_ANDROID_21 := yes\nHAS_LOVE := yes\n"
        "include $(call all-subdir-makefiles)\n")
    subprocess.run([make, "-j" + str(min(os.cpu_count() or 4, 8)), "APP_ABI=arm64-v8a",
                    "APP_PLATFORM=android-26", "APP_SUPPORT_FLEXIBLE_PAGE_SIZES=true",
                    "APP_LDFLAGS=-llog -landroid -lz -fuse-ld=lld -Wl,-z,max-page-size=16384",
                    "APP_SHORT_COMMANDS=true"], cwd=work, check=True)
    for name in ("liblove.so", "libmpg123.so", "libopenal.so", "libc++_shared.so"):
        shutil.copyfile(work / "libs/arm64-v8a" / name, native / name)


def check_alignment(path):
    with path.open("rb") as file:
        header = file.read(64)
        if header[:6] != b"\x7fELF\x02\x01" or struct.unpack_from("<H", header, 18)[0] != 183:
            raise ValueError(f"Expected arm64 ELF library: {path}")
        file.seek(struct.unpack_from("<Q", header, 32)[0])
        size, count = struct.unpack_from("<HH", header, 54)
        segments = [file.read(size) for _ in range(count)]
    load = [s for s in segments if struct.unpack_from("<I", s)[0] == 1]
    if not load or any(struct.unpack_from("<Q", s, 48)[0] < 16384 for s in load):
        raise ValueError(f"Not aligned for 16 KB Android systems: {path}")


def android_runtime(cache, out, from_source):
    drawable = out / "res/drawable-nodpi"
    drawable.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / "Assets/Custos.png", drawable / "custos.png")
    native = out / "jniLibs/arm64-v8a"
    native.mkdir(parents=True, exist_ok=True)
    if from_source:
        build_android_love(cache, out, native)
    else:
        with ZipFile(fetch(cache, "love.apk")) as z:
            for lib in ("liblove.so", "libmpg123.so", "libopenal.so", "libc++_shared.so"):
                (native / lib).write_bytes(z.read("lib/arm64-v8a/" + lib))
    sources = out / "java"
    with ZipFile(fetch(cache, "lovesrc.zip")) as z:
        for path in z.namelist():
            if path.count("/") == 1 and path.endswith("/license.txt"):
                (out / "Assets/Notices/LOVE-Android.txt").write_bytes(z.read(path))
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
    ap.add_argument("--source-love", action="store_true", help="Build LÖVE for 16 KB Android from pinned sources")
    options = ap.parse_args()
    android = options.platform == "android"
    target = "aarch64-linux-android" if android else "x86_64-pc-windows-msvc"
    build = options.build.resolve()
    out = build / options.platform
    cache = options.cache or build / "downloads"
    out.mkdir(parents=True, exist_ok=True)
    resources(cache, out, android)
    source = lovely(cache, out)
    if android:
        native = android_runtime(cache, out, options.source_love)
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
            if options.source_love:
                for path in native.glob("*.so"):
                    check_alignment(path)
        else:
            shutil.copyfile(core / "custos_core.dll", out / "custos_core.dll")
            shutil.copyfile(lib / "lovely.dll", native / "custos_lovely.dll")
            if sys.platform == "win32":
                subprocess.run([sys.executable, ROOT / "tests/portable.py", native,
                                out / "Assets/custos.love", native / "custos_lovely.dll"], check=True)
    print(out)


if __name__ == "__main__":
    main()
