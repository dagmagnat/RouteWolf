"""Record package dependencies, ELF architecture and build input fingerprints."""
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

output, sdk, firmware = map(Path, sys.argv[1:])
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
with tempfile.TemporaryDirectory(prefix='rw-firmware-') as scratch:
    root = Path(scratch) / 'root.squashfs'
    with tarfile.open(firmware) as archive:
        member = next(m for m in archive if m.isfile() and m.name.endswith('/root'))
        root.write_bytes(archive.extractfile(member).read())
    status = subprocess.check_output(['unsquashfs', '-cat', str(root), 'usr/lib/opkg/status'], text=True)
    release = subprocess.check_output(['unsquashfs', '-cat', str(root), 'etc/openwrt_release'], text=True)
    kernel = next(section for section in status.split('\n\n') if section.startswith('Package: kernel\n'))
    kernel_version = next(line.split(': ', 1)[1] for line in kernel.splitlines() if line.startswith('Version: '))
    kernel_package = next(p for p in packages if p['file'].startswith('kmod-amneziawg_'))
    dependency = re.search(r'kernel \(=\s*([^)]+)\)', kernel_package['control'])
    if not dependency or dependency[1] != kernel_version:
        raise SystemExit(f'SDK/firmware kernel ABI mismatch: {dependency} vs {kernel_version}')
    if "DISTRIB_RELEASE='26.10_b202611201234'" not in release:
        raise SystemExit('Unexpected firmware release.')
    print('Exact firmware kernel dependency verified:', kernel_version)
modules = list((sdk / 'build_dir').rglob('amneziawg.ko'))
vermagic = []
for module in modules:
    strings = subprocess.check_output(['strings', str(module)], text=True)
    vermagic.extend(line for line in strings.splitlines() if line.startswith(('vermagic=', 'version=')))
manifest = {'distribution': 'X-WRT', 'firmware': '26.10_b202611201234',
            'target': 'ramips/mt7620', 'architecture': 'mipsel_24kc',
            'board': 'xiaomi,miwifi-r3', 'hardware_tested': False,
            'kernel_package_version': kernel_version,
            'firmware_sha256': hashlib.sha256(firmware.read_bytes()).hexdigest(),
            'vermagic': sorted(set(vermagic)), 'packages': packages}
(output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
(output / 'SHA256SUMS').write_text(''.join(f"{p['sha256']}  {p['file']}\n" for p in packages))
tools = next(p for p in packages if p['file'].startswith('amneziawg-tools_'))
for value in [kernel_version, kernel_package['file'], tools['file']]:
    if not re.fullmatch(r'[A-Za-z0-9._+~:-]+', value):
        raise SystemExit('Unsafe build metadata.')
(output / 'build.env').write_text(
    "BUILD_RELEASE='26.10_b202611201234'\n"
    f"BUILD_KERNEL='{kernel_version}'\n"
    f"BUILD_MODULE='{kernel_package['file']}'\n"
    f"BUILD_TOOLS='{tools['file']}'\n")
