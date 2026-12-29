"""Verify public Custos archives on macOS. Only a complete set writes checksums."""
import argparse
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import plistlib
import posixpath
import stat
import struct
import subprocess
import tempfile
from zipfile import ZipFile

from portable import ROOT, RUNTIME, check_alignment

VERSION = "0.5.0"
BUILD = "7"
FILES = {
    "android": "Custos-Android-arm64.apk",
    "ios": "Custos-iOS.ipa",
    "mac": "Custos-macOS-arm64.zip",
    "windows": "Custos-Windows-x64.zip",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def scan(z, bootstrap=None, mac=False):
    seen = set()
    for entry in z.infolist():
        p = PurePosixPath(entry.filename)
        require(not p.is_absolute() and ".." not in p.parts and "\\" not in entry.filename
                and p.as_posix() == entry.filename.rstrip("/") and p not in seen,
                f"Duplicate or ambiguous path: {p}")
        seen.add(p)
        if entry.is_dir():
            continue
        if stat.S_ISLNK(entry.external_attr >> 16):
            target = z.read(entry).decode()
            path = posixpath.normpath(posixpath.join(str(p.parent), target))
            require(mac and path.startswith("Custos.app/Contents/Helpers/Runtime.app/Contents/Frameworks/"),
                    f"Unexpected symlink: {p}")
        require(not ({".git", ".gradle", ".idea", "xcuserdata", "__MACOSX"} & set(p.parts)),
                f"Development metadata: {p}")
        require(p.name.lower() not in {"balatro.exe", "steam_appid.txt", "launch.json", "instance.json",
                                      "loginusers.vdf", "runtime.log", ".ds_store", ".env", "local.properties"}
                and p.suffix.lower() not in {".jkr", ".mobileprovision", ".p12", ".pfx", ".jks",
                                              ".dpapi", ".keystore", ".pdb", ".custospack", ".ipa", ".apk"}
                and (p.suffix.lower() != ".love" or str(p) == bootstrap), f"Unexpected payload: {p}")
        data = z.read(entry)  # CRC validation also covers files we don't otherwise inspect.
        for prefix in [str(Path.home()) + "/", str(ROOT) + "/"]:
            require(prefix.encode() not in data and prefix.encode("utf-16le") not in data,
                    f"Local build path: {p}")


def notices(z, prefix, folder=None):
    for path in (ROOT / "Notices").rglob("*"):
        relative = path.relative_to(ROOT / "Notices")
        if not path.is_file() or (len(relative.parts) > 1 and relative.parts[0] != folder):
            continue
        name = prefix + "Notices/" + relative.as_posix()
        require(z.read(name).replace(b"\r\n", b"\n") == path.read_bytes().replace(b"\r\n", b"\n"),
                f"Outdated notice: {name}")


def apple(z, mac):
    scan(z, mac=mac)
    base = "Custos.app/Contents/" if mac else "Payload/Custos.app/"
    resources = base + ("Resources/" if mac else "")
    info = plistlib.loads(z.read(base + "Info.plist"))
    require((info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"])
            == ("com.bernic.custos", VERSION, BUILD), "Unexpected Apple identifier or version")
    notices(z, resources)
    for path in ("Notices/LOVE.txt", "Presets/Steamodded/LICENSE", "Presets/Steamodded/manifest.json",
                 "CustosBadge.png", "Assets.car"):
        require(z.getinfo(resources + path).file_size > 0, path)
    preset = resources + "Presets/"
    platform = "Desktop" if mac else "Mobile"
    require(z.read(preset + "CustosPlatform/lovely.toml") == (RUNTIME/platform/"lovely.toml").read_bytes(),
            "Wrong Apple platform preset")
    require((preset + "SilkTouch/SilkTouch.json" in z.namelist()) != mac, "Wrong touch preset")
    with tempfile.TemporaryDirectory() as temp:
        if mac:
            subprocess.run(["ditto", "-x", "-k", z.filename, temp], check=True)
            app = Path(temp)/"Custos.app"
            exe = app/"Contents/MacOS/Custos"
            subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
            require("Signature=adhoc" in subprocess.check_output(
                ["codesign", "-dv", app], text=True, stderr=subprocess.STDOUT), "Expected ad hoc signing")
            for path in ("MacOS/love", "Frameworks/liblovely.dylib"):
                require((app/"Contents/Helpers/Runtime.app/Contents"/path).is_file(), path)
        else:
            require(info["MinimumOSVersion"] == "18.0", "Wrong iOS deployment target")
            require(not any("/_CodeSignature/" in n for n in z.namelist()), "Unexpected iOS signature")
            exe = Path(z.extract(base + "Custos", temp))
        arch = subprocess.check_output(["lipo", "-archs", exe], text=True).strip()
        require(arch == "arm64", f"Unexpected Apple architecture: {arch}")
        commands = subprocess.check_output(["xcrun", "vtool", "-show-build", exe], text=True)
        require(("platform MACOS" if mac else "platform IOS\n") in commands, "Unexpected Apple platform")


def native_assets(z, android):
    prefix = "assets/" if android else "Custos/Assets/"
    scan(z, prefix + "custos.love")
    notices(z, prefix, "Android" if android else "Windows")
    with ZipFile(io.BytesIO(z.read(prefix + "custos.love"))) as boot:
        require(sorted(boot.namelist()) == ["conf.lua", "main.lua"], "Unexpected bootstrap files")
        for filename in ("conf.lua", "main.lua"):
            expected = (RUNTIME/"portable"/filename).read_bytes()
            if filename == "main.lua":
                expected = (RUNTIME/"quit.lua").read_bytes() + b"\n" + expected
            require(boot.read(filename) == expected, f"Unexpected bootstrap contents: {filename}")
    for mod in ("Steamodded", "CustosPlatform", "SilkTouch"):
        name = prefix + "Presets/" + mod + ".zip"
        if mod == "SilkTouch" and not android:
            require(name not in z.namelist(), "Unexpected desktop touch preset")
            continue
        with ZipFile(io.BytesIO(z.read(name))) as preset:
            scan(preset)
            if mod == "CustosPlatform":
                source = RUNTIME / ("Mobile" if android else "Desktop")
                require(preset.read("lovely.toml") == (source/"lovely.toml").read_bytes(), "Wrong preset")
                if android:
                    require(preset.read("impact.lua") == (RUNTIME/"portable/impact.lua").read_bytes(),
                            "Wrong haptics")
            else:
                require(any(Path(n).name.lower().startswith("license") for n in preset.namelist()),
                        f"Missing {mod} license")


def windows(z):
    native_assets(z, False)
    deps = json.loads(z.read("Custos/Custos.deps.json"))
    require(f"Custos/{VERSION}" in deps["libraries"], "Wrong Windows version")
    for name in ("Custos.pri", "App.xbf", "MainWindow.xbf", "Custos.dll", "coreclr.dll",
                 "Microsoft.ui.xaml.dll", "Runtime/license.txt"):
        require(z.getinfo("Custos/" + name).file_size > 0, name)
    for name in ("Custos.exe", "custos_core.dll", "Runtime/love.exe", "Runtime/custos_lovely.dll"):
        data = z.read("Custos/" + name)
        offset = struct.unpack_from("<I", data, 0x3c)[0]
        require(data[offset:offset+6] == b"PE\0\0\x64\x86", f"Expected x64 PE: {name}")
        if name.endswith(".dll"):
            require(b"vcruntime140.dll" not in data.lower(), f"Missing standalone CRT: {name}")


def android(z):
    native_assets(z, True)
    manifest = z.read("AndroidManifest.xml")
    for text in ("com.bernic.custos", VERSION):
        require(any(text.encode(enc) in manifest for enc in ("utf-8", "utf-16le")), text)
    require(all("com.bernic.custos.debug".encode(enc) not in manifest for enc in ("utf-8", "utf-16le")),
            "Debug Android package")
    require(z.getinfo("assets/Notices/LOVE-Android.txt").file_size > 0 and "classes.dex" in z.namelist(),
            "Missing Android assets")
    # Presence only. The signing machine also runs apksigner verify and zipalign.
    with open(z.filename, "rb") as f:
        f.seek(z.start_dir - 16)
        require(f.read(16) == b"APK Sig Block 42", "Missing APK signing block")
    libs = {"lib/arm64-v8a/lib" + s + ".so" for s in
            ("androidx.graphics.path", "love", "mpg123", "openal", "c++_shared",
             "custos_core", "custos_lovely", "custos_jni")}
    require({n for n in z.namelist() if n.endswith(".so")} == libs, "Unexpected Android libraries")
    with tempfile.TemporaryDirectory() as dest:
        for name in sorted(libs):
            check_alignment(Path(z.extract(name, dest)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?", default=ROOT/"Dist"/f"Custos-{VERSION}")
    parser.add_argument("--platform", choices=FILES, action="append")
    args = parser.parse_args()
    lines = []
    for platform in args.platform or FILES:
        name = FILES[platform]
        path = args.folder.resolve()/name
        with ZipFile(path) as z:
            if platform in ("mac", "ios"):
                apple(z, platform == "mac")
            else:
                (android if platform == "android" else windows)(z)
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        lines.append(f"{digest}  {name}\n")
        print("PASS", name, path.stat().st_size, digest)
    if not args.platform:
        (args.folder/"SHA256SUMS.txt").write_bytes("".join(lines).encode("ascii"))


if __name__ == "__main__":
    main()
