"""Optional network test. Seeds an isolated UI-test library, never executes mods."""
from argparse import ArgumentParser
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import tempfile
import zipfile

parser = ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path)
parser.add_argument("--root", type=Path, help="new directory to preserve for -CustosModTests")
args = parser.parse_args()


def verify(root):
    def call(op, **fields):
        query = json.dumps(dict(op=op, **fields))
        return json.loads(subprocess.check_output([args.binary.resolve(), root, query]))

    with ThreadPoolExecutor(3) as pool:
        counts = list(pool.map(lambda source: call("catalog_refresh", source=source),
                               ("bmi", "ledger", "thunderstore")))
    assert min(counts) > 0
    with zipfile.ZipFile(root / "synthetic.zip", "w") as z:
        z.writestr("main.lua", "-- test fixture")
        z.writestr("version.jkr", "TEST")
    game = call("import_game", path=str(root / "synthetic.zip"))
    inst = call("create", name="Custos Demo", game=game["id"])["id"]
    base = dict(instance=inst, online=True)
    first = call("catalog_page", **base)
    assert len(first["items"]) == 20 and first["pages"] > 1
    print("Source sizes (BMI, Ledger, Thunderstore)", counts, "unique", first["total"])
    keys = set()
    for n in range(1, first["pages"] + 1):
        result = call("catalog_page", **base, page=n)
        for item in result["items"]:
            assert item["key"] not in keys
            keys.add(item["key"])
    assert len(keys) == first["total"]
    installed = set()
    for source, name in (("bmi", "Fickle Fox"), ("ledger", "DebugPlus"), ("thunderstore", "ShopFilter")):
        rows = call("catalog_page", source=source, query=name, **base)["items"]
        item = next(r for r in rows if r["name"] == name)
        assert Path(call("catalog_icon", url=item["icon"])).is_file()
        receipt = call("catalog_install", instance=inst, key=item["key"], version=item["version"])
        installed.add(receipt["id"])
        print(source, receipt["name"], receipt["version"])
    local = call("catalog_page", instance=inst)
    assert installed == {item["modId"] for item in local["items"]}
    assert all(item["icon"] or item["localIcon"] for item in local["items"])
    assert local["enabledCount"] == 3
    print("PASS: pagination, three providers, remote icons and installed metadata")


if args.root:
    args.root.mkdir(parents=True, exist_ok=False)
    verify(args.root.resolve())
else:
    with tempfile.TemporaryDirectory(prefix="custos-catalog-") as temp:
        verify(Path(temp))
