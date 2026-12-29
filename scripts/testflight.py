"""Check a signed Custos iOS archive. Only --upload adds a TestFlight build."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

from verify_release import BUILD, ROOT, VERSION, require

BUNDLE = "com.bernic.custos"


def uuid(binary):
    rows = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", binary], text=True).splitlines()
    require(len(rows) == 1 and rows[0].startswith("UUID: ") and "(arm64)" in rows[0],
            f"Expected one arm64 UUID for {binary.name}")
    return rows[0].split()[1]


def verify(archive):
    metadata = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
    team = metadata.get("Team")
    require(team and metadata.get("SigningIdentity"), "Use a signed archive with --team")
    require(metadata["ApplicationPath"] == "Applications/Custos.app", "Unexpected archive product")
    app = archive / "Products/Applications/Custos.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    for props in (metadata, info):
        require((props["CFBundleIdentifier"], props["CFBundleShortVersionString"],
                 props["CFBundleVersion"]) == (BUNDLE, VERSION, BUILD), "Unexpected application or build")
    require(info["MinimumOSVersion"] == "18.0" and info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
            and set(info["UIDeviceFamily"]) == {1, 2}, "Expected iOS 18 for iPhone and iPad")
    require(set(info["UISupportedInterfaceOrientations~ipad"]) == {
        "UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
        "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
    }, "Missing iPad orientation")
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    entitlements = plistlib.loads(subprocess.check_output(
        ["codesign", "--display", "--entitlements", "-", "--xml", app], stderr=subprocess.DEVNULL))
    require(entitlements["com.apple.developer.team-identifier"] == team and
            entitlements["application-identifier"].partition(".")[2] == BUNDLE,
            "Unexpected signing team or application identifier")
    require(uuid(app / "Custos") == uuid(archive / "dSYMs/Custos.app.dSYM"), "Mismatched dSYM")
    require(plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes()) ==
            plistlib.loads((ROOT / "apple/PrivacyInfo.xcprivacy").read_bytes()), "Privacy manifest mismatch")
    icons = json.loads(subprocess.check_output(["xcrun", "assetutil", "--info", app / "Assets.car"]))
    require({"pad", "phone"} <= {icon.get("Idiom") for icon in icons
            if icon.get("AssetType") == "Icon Image" and icon.get("Name") == "Custos"
            and icon.get("PixelHeight") == icon.get("PixelWidth") == 1024 and icon.get("Opaque")},
            "Missing opaque 1024px app icons")
    for item in ("Launch Screen.nib", "CustosBadge.png", "Notices/LOVE.txt", "Notices/Rust.txt",
                 "Presets/Steamodded/manifest.json", "Presets/SilkTouch/SilkTouch.json"):
        require((app / item).stat().st_size > 0, f"Missing {item}")
    require((app / "Presets/CustosPlatform/lovely.toml").read_bytes() ==
            (ROOT / "runtime/Mobile/lovely.toml").read_bytes(), "Wrong platform preset")
    for file in app.rglob("*"):
        require(not file.is_symlink() and file.suffix.lower() not in {
            ".love", ".jkr", ".p12", ".pfx", ".p8", ".key", ".custospack", ".ipa", ".exe", ".vdf"
        } and file.name.lower() not in {
            "instance.json", "launch.json", "runtime.log", ".env", ".git", ".ds_store"
        }, f"Unexpected payload: {file.relative_to(app)}")
    print(f"Verified {BUNDLE} {VERSION} ({BUILD}) for iOS", flush=True)
    return team


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--validate", action="store_true", help="Send to Apple for validation only")
    actions.add_argument("--upload", action="store_true", help="Upload to App Store Connect")
    args = parser.parse_args()
    archive = args.archive.resolve()
    team = verify(archive)
    if not (args.validate or args.upload):
        return
    options = {
        "method": "validation" if args.validate else "app-store-connect",
        "destination": "upload", "signingStyle": "automatic", "teamID": team,
        "manageAppVersionAndBuildNumber": False, "stripSwiftSymbols": True, "uploadSymbols": True,
    }
    with tempfile.TemporaryDirectory(prefix="custos-testflight-") as tmp:
        folder = Path(tmp)
        plist = folder / "ExportOptions.plist"
        plist.write_bytes(plistlib.dumps(options))
        subprocess.run(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportOptionsPlist", plist,
                        "-exportPath", folder / "export", "-allowProvisioningUpdates"], check=True)


if __name__ == "__main__":
    main()
