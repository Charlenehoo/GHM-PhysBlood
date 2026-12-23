from pathlib import Path
import hashlib
import re
import struct
import sys
import zipfile

root = Path(__file__).resolve().parents[1]
dist = root / 'dist'
lua = root / 'addon/ghm_physblood/lua'
native = root / 'native'
remix = native / 'remix'
version = re.search(r'GHMPB\.Version = "([\d.]+)"', (lua / 'autorun/ghm_physblood.lua').read_text(encoding='utf-8-sig'))[1]
manifest = (lua / 'ghm_physblood/sh_shaderver.lua').read_text(encoding='utf-8-sig')
prefix = re.search(r'GHMPB\.ShaderPrefix = "(\w+)"', manifest)[1]
sizes = {prefix + k + '.vcs': int(v) for k,v in re.findall(r'(\w+)\s*=\s*(\d+)', manifest.split('files = {',1)[1])}
compiled = root / 'prebuilt/shaders/fxc'
if not sizes or f'version = "{version}"' not in manifest or sizes != {p.name:p.stat().st_size for p in compiled.glob('*.vcs')}:
    sys.exit('Shader manifest mismatch')
dist.mkdir(exist_ok=True)
outputs = {}

def checksum(data):
    return hashlib.sha256(data).hexdigest()

def sums(files):
    return ''.join(f'{checksum(data)}  {name}\n' for name,data in sorted(files.items())).encode()

def save(name, files):
    files['LICENSE.txt'] = root / 'LICENSE'
    entries = {name:p.read_bytes() for name,p in files.items()}
    for path,data in entries.items():
        if not path.endswith('.dll'):
            continue
        if data[:2] != b'MZ' or struct.unpack_from('<4sH',data,struct.unpack_from('<I',data,60)[0]) != (b'PE\0\0',0x8664):
            sys.exit('Expected Windows x64 module')
    entries['SHA256SUMS.txt'] = sums(entries)
    path = dist / f'GHM_PhysBlood_{name}_{version}.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        for key,data in sorted(entries.items()):
            archive.writestr(zipfile.ZipInfo(key, (2026,1,1,0,0,0)),data,compress_type=zipfile.ZIP_DEFLATED)
    with zipfile.ZipFile(path) as archive:
        if archive.testzip() is not None or any(archive.read(k) != v for k,v in entries.items()):
            sys.exit('ZIP integrity check failed')
    outputs[path.name] = path.read_bytes()

files = {'garrysmod/shaders/fxc/' + key:compiled / key for key in sizes}
for name in ('README.txt','Install_GHM_PhysBlood_Shaders.bat','Uninstall_GHM_PhysBlood_Shaders.bat'):
    files[name] = root / 'installer' / name
save('Shaders',files)

if '--shaders-only' not in sys.argv:
    solver = 'gmcl_ghmpb_native_v6_win64.dll'
    save('Droplets_x64', {'garrysmod/lua/bin/'+solver: native/'out'/solver, 'README.txt':native/'README.txt'})
    renderer = 'gmcl_ghmpb_remix_win64.dll'
    files = {'garrysmod/lua/bin/'+renderer:remix/renderer, 'README.txt':remix/'INSTALL.txt', 'THIRD_PARTY.txt':remix/'THIRD_PARTY.txt'}
    for name in ('mod.usda','pool.dds','pool_rough.dds','pool_km.dds','pool_km_rough.dds','wall_sheen.dds','air_transmission.dds'):
        files['rtx-remix/mods/ghm_physblood/'+name] = remix/'materials'/name
    save('RTX_Remix_x64',files)

(dist / 'SHA256SUMS.txt').write_bytes(sums(outputs))
print(sums(outputs).decode())
