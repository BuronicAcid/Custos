"""Exercise the same JSON API used by both apps against an isolated library."""
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

binary = Path(sys.argv[1]).resolve()
def call(op, fail=False, **fields):
    proc = subprocess.run([binary, library, json.dumps(dict(op=op, **fields))], capture_output=True)
    if fail:
        assert proc.returncode, (op, fields)
        return
    assert proc.returncode == 0, proc.stderr.decode()
    return json.loads(proc.stdout)

def game(script=b"return 1", entry="main.lua"):
    buf=io.BytesIO()
    with zipfile.ZipFile(buf,"w") as z:
        z.writestr(entry,script)
        z.writestr("version.jkr","1.0-test")
    return buf.getvalue()

with tempfile.TemporaryDirectory() as tmp:
    base=Path(tmp)
    library=base/"library"
    file=base/"game.love"
    file.write_bytes(game())
    first=call("import_game",path=str(file))
    assert call("import_game",path=str(file))==first
    exe=base/"Balatro.exe"
    exe.write_bytes(b"MZ"+b"\0"*4094+file.read_bytes())
    assert call("import_game",path=str(exe))==first
    file.write_bytes(game(script=b"return 2"))
    other=call("import_game",path=str(file))
    assert other["version"]==first["version"] and other["id"]!=first["id"]
    for blob in [game(entry="menu.lua"),b"broken",game().replace(b"return 1",b"return 0"),game(entry="../main.lua")]:
        file.write_bytes(blob)
        call("import_game",path=str(file),fail=True)
    a=call("create",name="A",game=first["id"])["id"]
    mod=base/"marker"
    mod.mkdir()
    (mod/"marker.json").write_text(json.dumps(dict(id="marker",name="Marker",version="1")))
    (mod/"main.lua").write_text("print('A')")
    original=call("install",instance=a,path=str(mod))["mods"]["marker"]["package"]
    plan=call("launch",instance=a)
    (Path(plan["save"])/"state").write_text("saved")
    b=call("clone",instance=a,name="B")["id"]
    archive=base/"update.zip"
    with zipfile.ZipFile(archive,"w") as z:
        z.write(mod/"marker.json","example/marker.json")
        z.writestr("example/main.lua","error('B')")
    changed=call("install",instance=b,path=str(archive))["mods"]["marker"]["package"]
    assert changed["digest"]!=original["digest"]
    run=call("launch",instance=b)
    assert Path(run["save"],"state").read_text()=="saved" and run["save"]!=plan["save"]
    assert Path(run["mods"],"marker/main.lua").read_text()=="error('B')"
    assert Path(plan["mods"],"marker/main.lua").read_text()=="print('A')"
    Path(run["log"]).write_text("stack traceback: B")
    assert "stack traceback: B" in call("logs",instance=b)
    call("toggle",instance=b,mod="marker",enabled=False)
    restored=call("launch",instance=b)
    assert not Path(restored["mods"],"marker").exists()
    assert Path(call("launch",instance=a)["mods"],"marker").exists()
    call("logs",instance="../x",fail=True)
print("PASS game import, fused EXE, validation, pinning, ZIP, clone, isolation, logs and recovery")
