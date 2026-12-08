"""Exercise pack sharing and snapshot restoration using two separate libraries."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

binary = Path(sys.argv[1]).resolve()
def call(root, op, **args):
    value = subprocess.check_output([binary, root, json.dumps(dict(op=op, **args))])
    return json.loads(value)

with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    mac, phone = root/'mac', root/'phone'
    game = root/'synthetic.love'
    with zipfile.ZipFile(game,'w') as z:
        z.writestr('main.lua','return true')
        z.writestr('version.jkr','QA')
    for lib in (mac, phone):
        game_id = call(lib, 'import_game', path=str(game))['id']
    def mod(name, directory, version):
        folder = directory/name
        folder.mkdir(parents=True)
        (folder/'mod.json').write_text(json.dumps(dict(id=name,name=name,version=version)))
        (folder/'main.lua').write_text('-- fixture '+version)
        return str(folder)
    m = mod('Fixture',root/'macmods','1')
    platform_mac = mod('CustosPlatform',root/'macmods','Mac')
    platform_ios = mod('CustosPlatform',root/'iosmods','iOS')
    first = call(mac,'create',game=game_id,name='A',presets=[m,platform_mac])['id']
    local = call(phone,'create',game=game_id,name='B',presets=[platform_ios])['id']
    path = Path(call(mac,'launch',instance=first)['save'])/'1'
    path.mkdir()
    (path/'save.jkr').write_bytes(b'fixture progress')
    call(mac,'toggle',instance=first,mod='Fixture',enabled=False)
    for kind in ('pack','snapshot'):
        dest = root/kind
        call(mac,'export_bundle',instance=first,kind=kind,path=str(dest))
        imported=call(phone,'import_bundle',path=str(dest),presets=[platform_ios])
        assert imported['mods']['CustosPlatform']['package']['version']=='iOS'
        assert not imported['mods']['Fixture']['enabled']
        state=Path(call(phone,'launch',instance=imported['id'])['save'])/'1/save.jkr'
        assert state.exists()==(kind=='snapshot')
        assert (imported['sync_id']==first)==(kind=='snapshot')
        if state.exists(): assert state.read_bytes()==b'fixture progress'
        if kind=='pack':
            result=call(phone,'apply_pack',instance=local,path=str(dest))
            assert result['id']==local and 'Fixture' in result['mods']
        with zipfile.ZipFile(dest) as z:
            assert not any(n.endswith('.love') or '/CustosPlatform/' in n for n in z.namelist())
            if kind=='snapshot':
                with zipfile.ZipFile(root/'corrupt','w') as bad:
                    for n in z.namelist(): bad.writestr(n,b'changed' if n=='save/1/save.jkr' else z.read(n))
                assert subprocess.run([binary,phone,json.dumps(dict(op='import_bundle',path=str(root/'corrupt')))],capture_output=True).returncode
    assert call(phone,'rename',instance=local,name='C')['name']=='C'
    assert 'Fixture' not in call(phone,'remove_mod',instance=local,mod='Fixture')['mods']
    call(phone,'delete',instance=local)
    assert isinstance(call(phone,'clean_cache'),int)
    assert local not in [i['id'] for i in call(phone,'list')['instances']]
    print('PASS pack / snapshot transfer, platform presets, save integrity, rename, remove, delete')
