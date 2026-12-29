#!/usr/bin/env python3
"""Build the macOS launcher or source-based iOS host without a game archive."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tarfile
import tempfile

root = Path(__file__).resolve().parents[1]
version, build_number = "0.5.0", "7"
build = Path(os.environ.get("CUSTOS_BUILD_DIR", root / ".build")).resolve()
build.mkdir(exist_ok=True)
os.environ["PATH"] += os.pathsep + str(Path.home() / ".cargo/bin")
os.chdir(root)
def run(*args, **kwargs):
    return subprocess.run(list(map(str, args)), check=True, **kwargs)

def output(*args):
    return run(*args, stdout=subprocess.PIPE).stdout.decode().strip()

def checkout(name, repo, commit):
    folder = build / name
    if not (folder / ".git").exists():
        run("git","init","-q",folder)
        run("git","-C",folder,"fetch","--depth=1",repo,commit)
        run("git","-C",folder,"checkout","-q","--detach","FETCH_HEAD")
    if output("git","-C",folder,"rev-parse","HEAD") != commit:
        raise RuntimeError(f"Unexpected revision of {folder}")
    return folder

args = argparse.ArgumentParser()
args.add_argument("platform", choices=["mac", "ios", "sim"])
args.add_argument("--team", help="Sign the device app with this development team")
args.add_argument("--dist", type=Path, default=root/"Dist", help="Directory for packaged releases")
args.add_argument("--archive", type=Path, help="Create an iOS .xcarchive instead of a standalone IPA")
args.add_argument("--allow-provisioning-updates", action="store_true",
                  help="Let Xcode manage signing assets for a signed iOS archive")
opt = args.parse_args()
if opt.archive:
    opt.archive = opt.archive.resolve()
    if opt.platform != "ios" or opt.archive.suffix != ".xcarchive":
        args.error("--archive requires ios and an .xcarchive output path")
    if opt.archive.exists():
        args.error("Archive already exists, specify a new path")
if opt.allow_provisioning_updates and not (opt.archive and opt.team):
    args.error("--allow-provisioning-updates requires --archive and --team")
sdk = {"mac":"macosx","ios":"iphoneos","sim":"iphonesimulator"}[opt.platform]
triple = {"mac":"aarch64-apple-darwin","ios":"aarch64-apple-ios","sim":"aarch64-apple-ios-sim"}[opt.platform]
# Cargo's C dependencies (notably Lovely's zstd) run before xcodebuild.
# Without an explicit minimum they can inherit the installed iOS SDK version.
if opt.platform != "mac":
    os.environ["IPHONEOS_DEPLOYMENT_TARGET"] = "18.0"
# Cargo records absolute panic locations even in optimized binaries. Use
# encoded flags so a checkout (or Cargo home) with spaces stays one argument.
if opt.platform != "sim":
    flags = os.environ.get("CARGO_ENCODED_RUSTFLAGS")
    flags = flags.split("\x1f") if flags else os.environ.get("RUSTFLAGS", "").split()
    cargo_home = Path(os.environ.get("CARGO_HOME", Path.home()/".cargo")).resolve()
    paths = {root: "Custos", build: "build", cargo_home: "cargo"}
    for prefix in sorted(paths, key=lambda p: len(str(p))):
        flags.append(f"--remap-path-prefix={prefix}={paths[prefix]}")
    os.environ["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(flags)
love = checkout("love","https://github.com/WilsontheWolf/lmm-love","01af71f2f4c33dd08533296d7a66dce0ab520b52")
deps = checkout("deps","https://github.com/WilsontheWolf/lmm-love-apple-dependencies","7ed89c5757b5c4d3e9c143cf910df01d92e59384")
for patch in (root / "runtime/love.patch", root / "runtime/mobile-menu.patch", root / "runtime/mobile-workers.patch", root / "runtime/mobile-language.patch", root / "runtime/steam-lifecycle.patch"):
    if subprocess.run(["git","-C",love,"apply","--reverse","--check",patch],capture_output=True).returncode:
        run("git","-C",love,"apply",patch)

# Keep boot.lua intact for repeatable git apply checks on cached worktrees.
# iOS already drains its persistent save, sound and HTTP workers on every exit.
engine = love / "src/modules/love"
boot = (engine / "boot.lua").read_text()
for needle, replacement in (
    ("local workers = {}", (root / "runtime/quit.lua").read_text() + "\nlocal workers = {}"),
    ('if love.thread and love.system.getOS() == "iOS" then trackGameWorkers() end',
     'if love.thread and love.system.getOS() == "iOS" then trackGameWorkers() else observeSaves() end'),
    ("if retval then\n\t\t\tfinishGameWorkers()",
     'if retval then\n\t\t\tfinishSaves(not inerror and retval ~= "custos-reload-language", print)\n\t\t\tfinishGameWorkers()'),
    ("\n\tfinishGameWorkers()\n\treturn 1", "\n\tfinishSaves(false, print)\n\tfinishGameWorkers()\n\treturn 1"),
):
    if boot.count(needle) != 1:
        raise ValueError("Unexpected LÖVE save lifecycle")
    boot = boot.replace(needle, replacement)
generated = engine / "custos_boot.lua"
if not generated.exists() or generated.read_text() != boot:
    generated.write_text(boot)
source = engine / "love.cpp"
cpp = source.read_text()
if '#include "boot.lua"' in cpp:
    source.write_text(cpp.replace('#include "boot.lua"', '#include "custos_boot.lua"'))
elif '#include "custos_boot.lua"' not in cpp:
    raise ValueError("Unexpected LÖVE bootstrap")
xcode = love/"platform/xcode"
platform_links = []
if opt.platform != "mac":
    from mobile_lovely import prepare
    platform_links.append(("ios/libraries", prepare(root, checkout, deps, sdk, triple)))
if opt.platform=="mac":
    mac_deps=checkout("mac-deps","https://github.com/love2d/love-apple-dependencies","5077db3cd05bc8323334e91d14e5847f7aa090a2")
    platform_links.append(("macosx/Frameworks",mac_deps/"macOS/Frameworks"))
for relative, source in platform_links:
    link = xcode / relative
    if link.is_symlink() and link.resolve()!=source.resolve(): link.unlink()
    if not link.is_symlink(): link.symlink_to(source)
run("cargo","build","--locked","--release","--lib","--target",triple)
lib = root/"target"/triple/"release/libcustos_core.a"
project = xcode/"love.xcodeproj/project.pbxproj"
# Generate the wrapper project from the pinned upstream manifest each time.
original = run("git","-C",love,"show","HEAD:platform/xcode/love.xcodeproj/project.pbxproj",stdout=subprocess.PIPE).stdout
manifest = json.loads(run("plutil","-convert","json","-o","-","--","-",input=original,stdout=subprocess.PIPE).stdout)
objs = manifest["objects"]
ios = next(o for o in objs.values() if o.get("isa")=="PBXNativeTarget" and o["name"]=="love-ios")

def install_resources(directory):
    presets = directory/"Presets"
    presets.mkdir(parents=True)
    def preset(name, repo, rev):
        src = checkout(name, repo, rev)
        shutil.copytree(src, presets/name, ignore=shutil.ignore_patterns(".git", ".github"))
    preset("Steamodded","https://github.com/Steamodded/smods","af0fdb1eb2c9e191262c128bc88bbc4da991e12d")
    if opt.platform != "mac":
        preset("SilkTouch","https://github.com/HuyTheKiller/SilkTouch","a8fbd9c9c9abe16e4aea0f83e04f0d837ff4a333")
    shutil.copytree(root/"runtime"/("Desktop" if opt.platform=="mac" else "Mobile"),presets/"CustosPlatform")
    run("sips", "-Z", "256", root/"Assets/Custos.png", "--out", directory/"CustosBadge.png")
    shutil.copytree(root/"Notices", directory/"Notices", ignore=shutil.ignore_patterns("Android", "Windows"))
    shutil.copyfile(love/"license.txt", directory/"Notices/LOVE.txt")
    shutil.copyfile(root/"apple/PrivacyInfo.xcprivacy", directory/"PrivacyInfo.xcprivacy")

if opt.archive:
    # Supply the resources before Xcode archives and signs. Never repackage
    # or modify an already signed device app or a public release artifact.
    inputs = tempfile.TemporaryDirectory(dir=build, prefix="archive-inputs-")
    stage = Path(inputs.name)
    install_resources(stage)
    phase = next(objs[k] for k in ios["buildPhases"] if objs[k]["isa"] == "PBXResourcesBuildPhase")
    phase["files"] = [k for k in phase["files"]
                      if objs[objs[k]["fileRef"]]["path"] != "Images.xcassets"]
    for f, kind in [(root/"Assets/Custos.icon", "folder.iconcomposer.icon"),
                    (stage/"Presets", "folder"), (stage/"Notices", "folder"),
                    (stage/"CustosBadge.png", "image.png"),
                    (stage/"PrivacyInfo.xcprivacy", "text.xml")]:
        key = hashlib.sha256(f.name.encode()).hexdigest()[:23].upper()
        objs[key+"0"] = dict(isa="PBXFileReference", lastKnownFileType=kind, path=str(f), sourceTree="<absolute>")
        objs[key+"1"] = dict(isa="PBXBuildFile", fileRef=key+"0")
        phase["files"].append(key+"1")
sources = next(objs[k] for k in ios["buildPhases"] if objs[k]["isa"]=="PBXSourcesBuildPhase")
for f in sorted((root/"apple").glob("*.swift")):
    if f.name == "Mac.swift": continue
    key = hashlib.sha256(f.name.encode()).hexdigest()[:23].upper()
    objs[key+"0"]={"isa":"PBXFileReference","lastKnownFileType":"sourcecode.swift","path":str(f),"sourceTree":"<absolute>"}
    objs[key+"1"]={"isa":"PBXBuildFile","fileRef":key+"0"}
    sources["files"].append(key+"1")
for k in objs[ios["buildConfigurationList"]]["buildConfigurations"]:
    settings = objs[k]["buildSettings"]
    settings.update(PRODUCT_NAME="Custos", PRODUCT_BUNDLE_IDENTIFIER="com.bernic.custos",
                    SWIFT_VERSION="5.0", SWIFT_OBJC_BRIDGING_HEADER=str(root/"core/custos.h"),
                    OTHER_LDFLAGS=['$(inherited)', '"$(CUSTOS_LIB)"','-framework','Security'])
    if opt.archive:
        settings.update(ASSETCATALOG_COMPILER_APPICON_NAME="Custos", CURRENT_PROJECT_VERSION=build_number,
                        MARKETING_VERSION=version, CODE_SIGN_STYLE="Automatic", SKIP_INSTALL="NO",
                        DEBUG_INFORMATION_FORMAT="dwarf-with-dsym", STRIP_INSTALLED_PRODUCT="YES",
                        STRIP_STYLE="non-global")
        if opt.team:
            settings["DEVELOPMENT_TEAM"] = opt.team
            settings.pop("CODE_SIGN_IDENTITY[sdk=iphoneos*]", None)
            settings["CODE_SIGN_IDENTITY"] = "Apple Development"
encoded = plistlib.dumps(manifest)
if project.read_bytes()!=encoded:
    temporary = project.with_suffix(f".{os.getpid()}.tmp")
    temporary.write_bytes(encoded)
    temporary.replace(project)
derived = build / ("xcode-"+sdk)
destination = {"mac":"generic/platform=macOS","ios":"generic/platform=iOS","sim":"generic/platform=iOS Simulator"}[opt.platform]
# Xcode embeds the simulator keychain group in the executable at link time.
# A standalone ad-hoc codesign after packaging cannot create this section.
signing = ["CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"] if opt.platform=="sim" else ["CODE_SIGNING_ALLOWED=NO"]
info_path=xcode/"ios/love-ios.plist"
info=plistlib.loads(info_path.read_bytes())
info["UIApplicationSceneManifest"]={
    "UIApplicationSupportsMultipleScenes":False,
    "UISceneConfigurations":{"UIWindowSceneSessionRoleApplication":[{
        "UISceneConfigurationName":"Custos","UISceneDelegateClassName":"CustosSceneDelegate"
    }]}
}
orientations=["UIInterfaceOrientationPortrait","UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"]
info["UISupportedInterfaceOrientations"]=orientations
info["UISupportedInterfaceOrientations~ipad"]=orientations+["UIInterfaceOrientationPortraitUpsideDown"]
info["CFBundleVersion"]="$(CURRENT_PROJECT_VERSION)" if opt.archive else "1.0"
if plistlib.loads(info_path.read_bytes())!=info: info_path.write_bytes(plistlib.dumps(info))
if opt.archive:
    derived = build/"xcode-ios-archive"
    if opt.team:
        # Let Xcode choose which products need signing. Forcing signing
        # globally would also require profiles for static library targets.
        signing = [f"DEVELOPMENT_TEAM={opt.team}"]
        if opt.allow_provisioning_updates:
            signing.append("-allowProvisioningUpdates")
    opt.archive.parent.mkdir(parents=True, exist_ok=True)
    signing += ["-archivePath",opt.archive,"archive"]
run("xcodebuild","-project",project.parent,"-scheme","love-macosx" if opt.platform=="mac" else "love-ios",
    "-configuration","Release","-derivedDataPath",derived,"-destination",destination,
    f"CUSTOS_LIB={lib}","ARCHS=arm64","ONLY_ACTIVE_ARCH=YES",*signing,"IPHONEOS_DEPLOYMENT_TARGET=18.0",
    "MACOSX_DEPLOYMENT_TARGET=14.0","ENABLE_USER_SCRIPT_SANDBOXING=NO","COPY_PHASE_STRIP=NO")
if opt.archive:
    inputs.cleanup()
    print(opt.archive)
    raise SystemExit(0)
products = derived/"Build/Products"
out = build/"products"/sdk/"Custos.app"
out.parent.mkdir(parents=True,exist_ok=True)
if out.exists(): shutil.rmtree(out)
if opt.platform=="mac":
    contents=out/"Contents"
    (contents/"MacOS").mkdir(parents=True)
    runtime=contents/"Helpers/Runtime.app"
    shutil.copytree(products/"Release/love.app",runtime,symlinks=True)
    archive = build/"lovely-aarch64-apple-darwin.tar.gz"
    if not archive.exists():
        run("curl","-fL","--retry","2","https://github.com/ethangreen-dev/lovely-injector/releases/download/v0.10.0/lovely-aarch64-apple-darwin.tar.gz","-o",archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest()!="77aeab72adb4e89a5ff6f4df17c4035236d047f46f7513092b042b1558302436":
        raise ValueError("Lovely archive checksum mismatch")
    with tarfile.open(archive) as tar:
        member=next(m for m in tar if Path(m.name).name=="liblovely.dylib" and m.isfile())
        (runtime/"Contents/Frameworks/liblovely.dylib").write_bytes(tar.extractfile(member).read())
    run("swiftc","-O","-target","arm64-apple-macos14","-parse-as-library","-import-objc-header",root/"core/custos.h",
        *sorted((root/"apple").glob("*.swift")),lib,"-framework","Security","-o",contents/"MacOS/Custos")
    run("xcrun","strip","-S",contents/"MacOS/Custos")
    (contents/"Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="com.bernic.custos",CFBundleExecutable="Custos",CFBundleName="Custos",CFBundlePackageType="APPL",CFBundleShortVersionString="0.1",CFBundleVersion="1",NSPrincipalClass="NSApplication")))
    resource_dir=contents/"Resources"
else:
    shutil.copytree(products/("Release-"+sdk)/"Custos.app",out,symlinks=True)
    if opt.platform == "ios":
        # Leave the dSYM in DerivedData. Drop the local source/debug map
        # from the device executable before any provisioning or signing.
        run("xcrun","strip","-S",out/"Custos")
    resource_dir=out
install_resources(resource_dir)
plist_path = (out/"Contents" if opt.platform=="mac" else out)/"Info.plist"
with tempfile.TemporaryDirectory(prefix="custos-icons-") as tmp:
    icons=Path(tmp)/"icons"
    icons.mkdir()
    partial=Path(tmp)/"partial.plist"
    targets=["--target-device","mac"] if opt.platform=="mac" else ["--target-device","iphone","--target-device","ipad"]
    run("xcrun","actool",root/"Assets/Custos.icon","--compile",icons,"--app-icon","Custos","--platform",sdk,
        "--minimum-deployment-target","14.0" if opt.platform=="mac" else "18.0",*targets,"--output-partial-info-plist",partial)
    shutil.copytree(icons,resource_dir,dirs_exist_ok=True)
    info=plistlib.loads(plist_path.read_bytes())
    info.update(plistlib.loads(partial.read_bytes()))
    info.update(CFBundleShortVersionString=version, CFBundleVersion=build_number)
    plist_path.write_bytes(plistlib.dumps(info))
product=out
staging=tempfile.TemporaryDirectory(prefix="custos-sign-")
out=Path(staging.name)/("Payload/Custos.app" if opt.platform=="ios" else "Custos.app")
out.parent.mkdir(exist_ok=True)
run("ditto","--norsrc","--noextattr",product,out)
if opt.platform=="ios" and opt.team:
    profiles=Path.home()/"Library/Developer/Xcode/UserData/Provisioning Profiles"
    for p in profiles.glob("*.mobileprovision"):
        profile=plistlib.loads(run("security","cms","-D","-i",p,stdout=subprocess.PIPE).stdout)
        if profile["Entitlements"]["application-identifier"] in (opt.team+".*",opt.team+".com.bernic.custos") and profile["Entitlements"].get("get-task-allow"):
            shutil.copy(p,out/"embedded.mobileprovision")
            break
    else: raise RuntimeError("No matching development provisioning profile")
    ent=build/"custos-entitlements.plist"
    ent.write_bytes(plistlib.dumps({"application-identifier":opt.team+".com.bernic.custos","com.apple.developer.team-identifier":opt.team,"get-task-allow":True}))
    run("xattr","-cr",out)
    run("codesign","--force","--sign","Apple Development","--entitlements",ent,out)
elif opt.platform!="ios":
    run("codesign","--force","--deep","--sign","-",out)
if opt.platform=="ios":
    ipa=product.parent/"Custos.ipa"
    ipa.unlink(missing_ok=True)
    run("/usr/bin/zip","-qr",ipa,"Payload",cwd=Path(staging.name))
    print(ipa)
run("ditto","--norsrc","--noextattr",out,product)
dist=opt.dist.resolve()
dist.mkdir(parents=True,exist_ok=True)
if opt.platform=="mac":
    archive=dist/"Custos-macOS-arm64.zip"
    run("ditto","-c","-k","--norsrc","--keepParent",out,archive)
    print(archive)
elif opt.platform=="ios":
    shutil.copyfile(ipa,dist/"Custos-iOS.ipa")
print(product)
