"""Check game-produced evidence from the two fixture instance directories."""
from pathlib import Path
import argparse
import json
import re

parser=argparse.ArgumentParser()
parser.add_argument("instances",type=Path, help="Instance directories, including runs/ and save/")
args=parser.parse_args()
verified=set()
for instance in args.instances.iterdir():
    if not (instance/"instance.json").is_file(): continue
    record=json.loads((instance/"instance.json").read_bytes())
    if record["name"] not in ("Custos A","Custos B"): continue
    label=record["name"].split()[-1]
    marker="Marker"+label
    saved=set()
    resumed=set()
    for run in sorted((instance/"runs").glob("*/runtime.log")):
        log=run.read_text(errors="replace")
        plan=json.loads(run.with_name("launch.json").read_text())
        if f"CUSTOS_LOADED\t{marker}\t" not in log: continue
        if f'CUSTOS_LOADED\t{marker}\t{plan["save"]}\t{plan["mods"]}' not in log:
            raise ValueError(f"Game used unexpected directories in {run}")
        other="MarkerB" if label=="A" else "MarkerA"
        assert f"CUSTOS_LOADED\t{other}\t" not in log
        assert "save worker timed out" not in log, run
        found=re.findall(r'CUSTOS_(SAVED|QUEUED|RESUMED)\t'+marker+r'\t([^\s]+)',log)
        for event,seed in found:
            if event in {"SAVED","QUEUED"}: saved.add(seed)
            elif seed in saved: resumed.add(seed)
    assert resumed, f"Missing a save and subsequent resume with the same seed for {marker}"
    assert any(p.stat().st_size>0 for p in (instance/"save").glob("*/save.jkr"))
    verified.add(label)
    print(record["name"],sorted(resumed))
assert verified=={"A","B"}
