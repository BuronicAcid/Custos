"""Exercise the exact portable bootstrap and Lovely loader without game data."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import time
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument("runtime", type=Path, help="Directory containing love.exe and lua51.dll or love.app")
parser.add_argument("bootstrap", type=Path)
parser.add_argument("bridge", type=Path)
args = parser.parse_args()
runtime = args.runtime.resolve()
if os.name == "nt":
    love = runtime / "love.exe"
    lua = runtime / "lua51.dll"
    phys = runtime / "love.dll"
else:
    mac = runtime / "love.app/Contents"
    love = mac / "MacOS/love"
    lua = mac / "Frameworks/Lua.framework/Lua"
    phys = mac / "Frameworks/love.framework/love"

with tempfile.TemporaryDirectory() as work:
    folder = Path(work) / "Custos 测试 🎮"
    save = folder / "save"
    mods = folder / "Mods"
    game = folder / "fixture.love"
    flag = folder / "running"
    log = folder / "runtime.log"
    save.mkdir(parents=True)
    (mods / "Demo").mkdir(parents=True)
    (mods / "Demo/lovely.toml").write_text("""
[manifest]
version = "1.0.0"
priority = 1

[[patches]]
[patches.pattern]
target = "sample.lua"
pattern = "return 10"
position = "at"
match_indent = true
payload = "return 21"

[[patches]]
[patches.pattern]
target = "main.lua"
pattern = "local multiplier = 1"
position = "at"
match_indent = true
payload = "local multiplier = 2"
""", encoding="utf-8")
    with zipfile.ZipFile(game, "w") as z:
        z.writestr("sample.lua", "return 10\n")
        z.writestr("engine/save_manager.lua", """
require("love.filesystem")
require("love.timer")
local input = love.thread.getChannel("save_request")
while true do
    local text = input:demand()
    love.timer.sleep(.08)
    assert(love.filesystem.write("queued.txt", text))
end
""")
        z.writestr("conf.lua", """
function love.conf(t)
    t.window = false
    t.modules.audio = false
    t.modules.graphics = false
    t.modules.window = false
    CUSTOS_TEST_CONFIGURED = true
end
""")
        z.writestr("main.lua", """
local multiplier = 1
local answer = require("sample") * multiplier
assert(CUSTOS_TEST_CONFIGURED and answer == 42, 'Missing patches or game configuration')
assert(require("lovely").mod_dir)
assert(love.filesystem.write("probe.txt", tostring(answer)))
assert(love.filesystem.read("probe.txt") == "42")
local worker = love.thread.newThread([[
    require("love.filesystem")
    assert(love.filesystem.write("worker.txt", "saved"))
]])
worker:start()
local saves = love.thread.newThread("engine/save_manager.lua")
saves:start()
function love.run()
    local deadline = love.timer.getTime() + .45
    return function()
        love.timer.sleep(.01)
        if love.timer.getTime() > deadline then
            worker:wait()
            love.thread.getChannel("save_request"):push("at-quit")
            return 0
        end
    end
end
""")
    env = dict(os.environ, CUSTOS_INSTANCE="probe", CUSTOS_RUNNING=str(flag),
        CUSTOS_LOVELY=args.bridge.name if os.name == "nt" else str(args.bridge.resolve()), CUSTOS_RUN_LOG=str(log),
        CUSTOS_LUA=str(lua), CUSTOS_PHYSFS=phys.name if os.name == "nt" else str(phys), CUSTOS_GAME=str(game),
        CUSTOS_SAVE=str(save), LOVELY_MOD_DIR=str(mods))
    active = False
    with (folder / "host.log").open("wb") as output:
        proc = subprocess.Popen([love, args.bootstrap.resolve()], env=env, cwd=runtime,
                                stdout=output, stderr=output)
        until = time.monotonic() + 12
        while proc.poll() is None and time.monotonic() < until:
            active |= flag.is_file()
            time.sleep(.025)
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    if proc.returncode != 0 or not active:
        for p in (log, folder / "host.log"):
            if p.is_file():
                print(p.read_text(encoding="utf8", errors="replace")[-3000:])
    assert proc.returncode == 0, proc.returncode
    assert active and not flag.exists(), "Missing start/stop events"
    assert (save / "probe.txt").read_text() == "42"
    assert (save / "worker.txt").read_text() == "saved"
    assert b"Custos: runtime initialized" in log.read_bytes(), "Missing Lua log at Unicode path"
    assert (save / "queued.txt").is_file(), "Lost a save queued during quit"
    assert (save / "queued.txt").read_text() == "at-quit"
    print("PASS: configuration, Lovely, isolated saves, quit flush, Unicode log and play events")
