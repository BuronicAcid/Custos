"""Offline host tests. Run with python3 tests/steam_lifecycle.py on macOS."""
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

# Compile the real Mac notification function in a tiny GUI-runtime substitute.
# It writes a readiness marker before waiting for the test to allow each step.
patch = (root / "runtime/steam-lifecycle.patch").read_text()
added = "\n".join(line[1:] for line in patch.splitlines() if line.startswith("+"))
signal = added.split("#elif defined(LOVE_MACOSX)\n", 1)[1].split("#endif", 1)[0]
mock = """
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
""" + signal + """
int main(void) {
    alarm(15);
    if (chdir(getenv("CUSTOS_SAVE")) != 0) return 3;
    if (!strcmp(getenv("CUSTOS_GAME"), "failed")) return 8;
    puts("loading");
    fflush(stdout);
    while (access("start", F_OK)) usleep(10000);
    custos_game_playing(1);
    while (access("exit", F_OK)) {
        if (!access("error", F_OK)) {
            custos_game_playing(0);
            while (access("exit", F_OK)) usleep(10000);
            break;
        }
        usleep(10000);
    }
    return 0;
}
"""

with tempfile.TemporaryDirectory(prefix="custos-life-") as tmp:
    work = Path(tmp)
    contents = work / "Contents/Helpers/Runtime.app/Contents"
    (contents / "Frameworks").mkdir(parents=True)
    (contents / "MacOS").mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleExecutable": "fixture", "CFBundlePackageType": "APPL"
    }))
    for flags, output, source in [
        (["-dynamiclib"], "Frameworks/liblovely.dylib", "int fixture = 1;"),
        ([], "MacOS/fixture", mock),
    ]:
        subprocess.run(["xcrun", "clang", "-x", "c", *flags, "-o", contents / output, "-"],
                       input=source, text=True, check=True)
    subprocess.run([
        "xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
        "-module-cache-path", work / "cache", "-target", "arm64-apple-macos14",
        root / "apple/Library.swift", root / "apple/SteamLifecycle.swift",
        root / "tests/SteamLifecycleTests.swift", "-o", work / "host"
    ], check=True)
    subprocess.run([work / "host"], cwd=work, check=True, timeout=25)
