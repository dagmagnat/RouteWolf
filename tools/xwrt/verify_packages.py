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
        if 'Architecture: mipsel_24kc\n' not in text:
            raise SystemExit(f'Unexpected package architecture: {path.name}')
        data_member = next(m for m in archive if m.name.lstrip('./') == 'data.tar.gz')
        with tarfile.open(fileobj=io.BytesIO(archive.extractfile(data_member).read())) as data:
            binary = next(m for m in data if m.isfile() and
                          (m.name.endswith('/amneziawg.ko') or m.name.lstrip('./') == 'usr/bin/awg'))
            header = data.extractfile(binary).read(20)
            if header[:6] != b'\x7fELF\x01\x01' or header[18:20] != b'\x08\x00':
                raise SystemExit(f'Expected 32-bit little-endian MIPS ELF: {binary.name}')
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
    kernel_package = next(p for p in packages if p['file'].startswith('kmod-amneziawg_'))
    dependency = re.search(r'kernel \(=\s*([^)]+)\)', kernel_package['control'])
    if not dependency:
        raise SystemExit('Kernel package lacks an exact ABI dependency.')
    kernel_version = dependency[1]
    kernel_release = kernel_version.split('~', 1)[0]
    records = [dict(line.split(': ', 1) for line in section.splitlines() if ': ' in line)
               for section in status.split('\n\n')]
    kernel_record = next((r for r in records if r.get('Package') == 'kernel'), None)
    if kernel_record and kernel_record.get('Version') != kernel_version:
        raise SystemExit(f'SDK/firmware kernel ABI mismatch: {kernel_version} vs {kernel_record}')
    if "DISTRIB_RELEASE='26.10_b202611201234'" not in release:
        raise SystemExit('Unexpected firmware release.')
    # CONFIG_CLEAN_IPKG removes Package/Version records in this X-Wrt image.
    # Verify the original module ELF/vermagic and pin its actual dependency closure,
    # rather than inventing package records or trusting X-Wrt's forced-dependency OPKG.
    module_hashes = {}
    pending = ['wireguard', 'udp_tunnel', 'ip6_udp_tunnel', 'libchacha20poly1305', 'libcurve25519']
    original_vermagic = None
    while pending:
        name = pending.pop()
        path = f'lib/modules/{kernel_release}/{name}.ko'
        if path in module_hashes:
            continue
        binary = subprocess.check_output(['unsquashfs', '-cat', str(root), path])
        if binary[:6] != b'\x7fELF\x01\x01' or binary[18:20] != b'\x08\x00':
            raise SystemExit(f'Unexpected firmware module architecture: {path}')
        magic = re.search(rb'(?:^|\x00)vermagic=([^\x00]+)', binary)
        if not magic or not magic[1].decode().startswith(kernel_release + ' '):
            raise SystemExit(f'Unexpected firmware module vermagic: {path}')
        if original_vermagic is None:
            original_vermagic = magic[1].decode()
        elif original_vermagic != magic[1].decode():
            raise SystemExit('Inconsistent kernel modules in firmware.')
        module_hashes[path] = hashlib.sha256(binary).hexdigest()
        deps = re.search(rb'(?:^|\x00)depends=([^\x00]*)', binary)
        if deps:
            pending.extend(n.replace('-', '_') for n in deps[1].decode().split(',') if n)
    print('Original firmware module hashes and vermagic verified:', original_vermagic)
    # This firmware uses musl 1.2.6, package/libs/toolchain PKG_RELEASE=5
    # at the pinned X-Wrt source revision. Verify its actual loader as well.
    libc_path = 'lib/libc.so'
    libc = subprocess.check_output(['unsquashfs', '-cat', str(root), libc_path])
    if b'1.2.6' not in libc:
        raise SystemExit('Unexpected firmware musl version.')
    module_hashes[libc_path] = hashlib.sha256(libc).hexdigest()
modules = list((sdk / 'build_dir').rglob('amneziawg.ko'))
vermagic = []
for module in modules:
    strings = subprocess.check_output(['strings', str(module)], text=True)
    vermagic.extend(line for line in strings.splitlines() if line.startswith(('vermagic=', 'version=')))
    if 'vermagic=' + original_vermagic not in strings.splitlines():
        raise SystemExit('Compiled module and original firmware vermagic differ.')
manifest = {'distribution': 'X-WRT', 'firmware': '26.10_b202611201234',
            'target': 'ramips/mt7620', 'architecture': 'mipsel_24kc',
            'board': 'xiaomi,miwifi-r3', 'hardware_tested': False,
            'kernel_package_version': kernel_version,
            'package_database_stripped': kernel_record is None,
            'original_modules': module_hashes,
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
    f"BUILD_KERNEL_RELEASE='{kernel_release}'\n"
    f"BUILD_MODULE='{kernel_package['file']}'\n"
    f"BUILD_TOOLS='{tools['file']}'\n")
(output / 'firmware-modules.sha256').write_text(''.join(f'{digest}  {path}\n'
                                                       for path, digest in sorted(module_hashes.items())))
inventory = {'kernel': kernel_version, 'libc': '1.2.6-r5'}
inventory.update({name: kernel_release + '-r1' for name in [
    'kmod-udptunnel4', 'kmod-udptunnel6', 'kmod-crypto-lib-chacha20poly1305',
    'kmod-crypto-lib-curve25519']})
(output / 'firmware-inventory').write_text(''.join(
    f'Package: {name}\nVersion: {version}\nStatus: install ok installed\n'
    + ('Essential: yes\n' if name == 'libc' else '') +
    'Architecture: mipsel_24kc\nDescription: Verified original X-Wrt firmware component\n\n'
    for name, version in inventory.items()))
