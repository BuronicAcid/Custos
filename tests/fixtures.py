"""Create two isolated, user-owned game fixtures for the platform acceptance tests."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

parser=argparse.ArgumentParser()
parser.add_argument("library",type=Path)
parser.add_argument("game",type=Path)
parser.add_argument("presets",type=Path)
parser.add_argument("--binary",type=Path,default=Path("target/debug/custos-core"))
parser.add_argument("--with-fault", action="store_true", help="Install a failing mod in B for the recovery test")
probe = parser.add_mutually_exclusive_group()
probe.add_argument("--with-language", action="store_true", help="Exercise the language menu in both directions")
probe.add_argument("--with-menu-quit", action="store_true", help="Quit from the menu after queuing a test save")
args=parser.parse_args()
if args.library.exists():
    parser.error("choose a new test library")
def call(op,**data):
    return json.loads(subprocess.check_output([args.binary.resolve(),args.library,json.dumps(dict(op=op,**data))]))
game=call("import_game",path=str(args.game))
with tempfile.TemporaryDirectory() as temp:
    for label in ["A","B"]:
        ident="Marker"+label
        marker=Path(temp)/ident
        marker.mkdir()
        (marker/"marker.json").write_text(json.dumps(dict(id=ident,name="Marker "+label,main_file="main.lua",author=["Custos"],description="Acceptance fixture",prefix="ct"+label.lower(),version="1.0.0")))
        script, prefix = "probe.lua", "Custos "
        if args.with_menu_quit:
            script, prefix = "relaunch.lua", "Custos Quit "
        elif args.with_language:
            script, prefix = "language.lua", "Custos Language "
        shutil.copy(Path(__file__).with_name(script),marker/"main.lua")
        name = prefix + label
        record=call("create",name=name,game=game["id"],presets=[str(p) for p in args.presets.iterdir() if p.is_dir()]+[str(marker)])
        if args.with_fault and label == "B":
            broken = Path(temp) / "CustosFault"
            broken.mkdir()
            metadata = dict(id="CustosFault", name="Custos Fault", author=["Custos"], prefix="ctfault",
                            version="1.0.0", description="Acceptance fixture", main_file="main.lua")
            (broken / "mod.json").write_text(json.dumps(metadata))
            (broken / "main.lua").write_text("error('Custos intentional startup failure')")
            call("install", instance=record["id"], path=str(broken))
        print(record["name"],record["id"])

    if (args.presets/"SilkTouch").is_dir():
        probe=Path(temp)/"TouchProbe"
        probe.mkdir()
        (probe/"mod.json").write_text(json.dumps(dict(id="TouchProbe",name="Touch probe",author=["Custos"],prefix="cttouch",version="1.0.0",description="Fixture",main_file="main.lua")))
        shutil.copy(Path(__file__).with_name("touch.lua"),probe/"main.lua")
        record=call("create",name="Custos Touch",game=game["id"],presets=[str(p) for p in args.presets.iterdir() if p.is_dir()]+[str(probe)])
        print(record["name"],record["id"])
