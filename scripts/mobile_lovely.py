"""Assemble the pinned LuaJIT objects and Custos' per-launch Lovely runtime."""
from pathlib import Path
import shutil
import subprocess
import tempfile


def prepare(root, checkout, deps, sdk, triple):
    run = subprocess.run
    lovely = checkout("lovely10", "https://github.com/ethangreen-dev/lovely-injector",
                      "85d4f0426021aea6ceaaa1d6503ba775e9ef54b3")
    patch = root / "runtime/lovely-ios.patch"
    if run(["git", "apply", "--reverse", "--check", patch], cwd=lovely, capture_output=True).returncode:
        run(["git", "apply", patch], cwd=lovely, check=True)
    run(["cargo", "+stable", "build", "--release", "--locked", "-p", "liblovely", "--target", triple],
        cwd=lovely, check=True)
    source = deps / "iOS/libraries"
    libraries = deps.parent / ("libraries-" + sdk)
    libraries.mkdir(exist_ok=True)
    for framework in source.iterdir():
        target = libraries / framework.name
        if framework.name != "Lua.xcframework" and not target.exists():
            target.symlink_to(framework)

    sim = sdk == "iphonesimulator"
    variant = "ios-arm64-simulator" if sim else "ios-arm64"
    name = "libluajit_sim.a" if sim else "libluajit_device.a"
    framework = libraries / "Lua.xcframework"
    dest = framework / variant
    dest.mkdir(parents=True, exist_ok=True)
    lua = source / framework.name
    shutil.copyfile(lua / "Info.plist", framework / "Info.plist")
    shutil.copytree(lua / variant / "Headers", dest / "Headers", dirs_exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        thin = tmp / "lua.a"
        run(["lipo", lua / variant / name, "-thin", "arm64", "-output", thin], check=True)
        members = subprocess.check_output(["ar", "-t", thin], text=True).splitlines()
        objects = [m for m in members if m.startswith(("lj_", "lib_")) and m.endswith(".o")]
        assert "lib_aux.o" in objects and "lj_load.o" in objects
        run(["ar", "-x", thin, *objects], cwd=tmp, check=True)
        target = "arm64-apple-ios18.0" + ("-simulator" if sim else "")
        sysroot = subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True).strip()
        run(["xcrun", "clang", "-target", target, "-isysroot", sysroot, "-I", dest / "Headers",
             "-I", lovely / "crates/liblovely", "-c", root / "runtime/lovely-bridge.c", "-o", "bridge.o"],
            cwd=tmp, check=True)
        run(["xcrun", "libtool", "-static", "-o", dest / name, *objects, "bridge.o",
             lovely / "target" / triple / "release/liblovely.a"], cwd=tmp, check=True)
    return libraries
