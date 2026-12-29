"""Run the shipping macOS host through the Rust launch contract and verify real saves."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

parser=argparse.ArgumentParser()
parser.add_argument("app",type=Path)
parser.add_argument("game",type=Path)
parser.add_argument("--save-and-quit", action="store_true", help="Quit in the same frame as the save request")
args=parser.parse_args()
contents=args.app.resolve()/"Contents"
runtime=contents/"Helpers/Runtime.app/Contents"
binary=Path("target/debug/custos-core").resolve()

def call(op,**fields):
    return json.loads(subprocess.check_output([binary,library,json.dumps(dict(op=op,**fields))]))

def launch(id,marker,want):
    plan=call("launch",instance=id)
    env=dict(os.environ,CUSTOS_GAME=plan["game"],CUSTOS_SAVE=plan["save"],LOVELY_MOD_DIR=plan["mods"],DYLD_INSERT_LIBRARIES=str(runtime/"Frameworks/liblovely.dylib"))
    if args.save_and_quit: env["CUSTOS_TEST_SAVE_QUIT"] = "1"
    log=Path(plan["log"])
    with log.open("wb") as f:
        process=subprocess.Popen([runtime/"MacOS/love"],env=env,stdout=f,stderr=f)
        try:
            deadline=time.monotonic()+65
            while time.monotonic()<deadline:
                text=log.read_text(errors="replace")
                if want in text and (want.startswith("CUSTOS_") or "stack traceback" in text.lower()):
                    assert ("MarkerB" if marker=="MarkerA" else "MarkerA") not in text
                    if want.startswith("CUSTOS_"):
                        if args.save_and_quit:
                            assert process.wait(timeout=12) == 0
                            assert "save worker timed out" not in log.read_text(errors="replace")
                        assert plan["save"] in text and plan["mods"] in text
                        assert (Path(plan["save"])/"1/save.jkr").is_file()
                    print(marker,want,flush=True)
                    return
                if process.poll() is not None: break
                time.sleep(.5)
            raise RuntimeError(text[-6000:])
        finally:
            if process.poll() is None: process.terminate()
            try: process.wait(timeout=5)
            except subprocess.TimeoutExpired: process.kill();process.wait()

with tempfile.TemporaryDirectory(prefix="custos-acceptance-") as temp:
    library=Path(temp)/"library"
    subprocess.run(["python3",Path(__file__).with_name("fixtures.py"),library,args.game,contents/"Resources/Presets"],check=True)
    items={i["name"]:i["id"] for i in call("list")["instances"]}
    for expected in ["CUSTOS_QUEUED" if args.save_and_quit else "CUSTOS_SAVED","CUSTOS_RESUMED"]:
        with ThreadPoolExecutor(max_workers=2) as pool:
            pair = [pool.submit(launch, items["Custos "+label], "Marker"+label, expected)
                    for label in ["A","B"]]
            for result in pair:
                result.result()
    broken=Path(temp)/"Broken"
    broken.mkdir()
    (broken/"broken.json").write_text(json.dumps(dict(id="CustosFault",name="Fault",main_file="main.lua",author=["Custos"],description="Fixture",prefix="ctfault",version="1.0.0")))
    (broken/"main.lua").write_text("error('Custos intentional startup failure')")
    b=items["Custos B"]
    call("install",instance=b,path=str(broken))
    launch(b,"MarkerB","Custos intentional startup failure")
    logs=call("logs",instance=b)
    assert "Custos intentional startup failure" in logs and "stack traceback" in logs.lower()
    call("toggle",instance=b,mod="CustosFault",enabled=False)
    launch(items["Custos A"],"MarkerA","CUSTOS_RESUMED")
    launch(b,"MarkerB","CUSTOS_RESUMED")
