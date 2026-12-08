"""Run the touch fixture on an iPhone and verify the game acknowledged the purchase."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time

p=argparse.ArgumentParser()
p.add_argument("device")
p.add_argument("instance")
p.add_argument("xctestrun",type=Path)
p.add_argument("result",type=Path)
a=p.parse_args()
started=time.time()
game="com.bernic.custos"
runner="com.bernic.custos.acceptance.xctrunner"
src="Library/Application Support/Custos/instances/"+a.instance+"/save/touch-targets.json"
def transfer(direction,bundle,source,target):
    return subprocess.run(["xcrun","devicectl","device","copy",direction,"-q","-t","5","-d",a.device,"--domain-type","appDataContainer","--domain-identifier",bundle,"--source",source,"--destination",target],capture_output=True).returncode==0

with tempfile.TemporaryDirectory() as td:
    file=Path(td)/"input.json"
    test=subprocess.Popen(["xcodebuild","test-without-building","-xctestrun",a.xctestrun,"-destination","id="+a.device,"-parallel-testing-enabled","NO","-only-testing:CustosUITests/LaunchTests/testTouchPurchase","-resultBundlePath",a.result])
    last=None
    while test.poll() is None:
        if transfer("from",game,src,file):
            try: data=json.loads(file.read_text())
            except ValueError: data={}
            if data.get("epoch",0)>=int(started)-2 and data!=last and transfer("to",runner,file,"tmp/custos-touch.json"):
                print("Game reported",data,flush=True)
                last=data
        time.sleep(.5)
    if test.returncode or not last or last["action"]!="done":
        raise SystemExit("The game did not confirm a completed purchase")
