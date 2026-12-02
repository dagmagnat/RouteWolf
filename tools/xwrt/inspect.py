"""Record package dependencies, ELF architecture and build input fingerprints."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile

output, sdk = map(Path, sys.argv[1:])
packages = []
for path in sorted(output.glob('*.ipk')):
    with tarfile.open(path) as archive:
        control_member = next(m for m in archive if m.name.lstrip('./') == 'control.tar.gz')
        with tarfile.open(fileobj=io.BytesIO(archive.extractfile(control_member).read())) as control:
            member = next(m for m in control if m.name.lstrip('./') == 'control')
            text = control.extractfile(member).read().decode()
    packages.append({'file': path.name, 'sha256': hashlib.sha256(path.read_bytes()).hexdigest(),
                     'control': text})
    print(text)
if not any(p['file'].startswith('kmod-amneziawg_') for p in packages):
    raise SystemExit('No native OPKG kernel package produced; do not install this build.')
if not any(p['file'].startswith('amneziawg-tools_') for p in packages):
    raise SystemExit('No tools package produced.')
modules = list((sdk / 'build_dir').rglob('amneziawg.ko'))
vermagic = []
for module in modules:
    strings = subprocess.check_output(['strings', str(module)], text=True)
    vermagic.extend(line for line in strings.splitlines() if line.startswith(('vermagic=', 'version=')))
manifest = {'distribution': 'X-WRT', 'firmware': '26.10_b202611201234',
            'target': 'ramips/mt7620', 'architecture': 'mipsel_24kc',
            'board': 'xiaomi,miwifi-r3', 'hardware_tested': False,
            'vermagic': sorted(set(vermagic)), 'packages': packages}
(output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
(output / 'SHA256SUMS').write_text(''.join(f"{p['sha256']}  {p['file']}\n" for p in packages))
