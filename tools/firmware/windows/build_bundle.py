#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build the native encoder and a bounded offline Windows distribution."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent
SDK_SHA = 'dcbdb5f4843eff638e4a5e8be0e2486a3c5483df73c70823618db8e66f609ec2'


def build(work, output):
    work.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    sdk = work / 'lzma-4.65.tar.bz2'
    blob = urllib.request.urlopen('https://sources.openwrt.org/lzma-4.65.tar.bz2', timeout=60).read()
    if hashlib.sha256(blob).hexdigest() != SDK_SHA:
        raise ValueError('SDK checksum mismatch')
    sdk.write_bytes(blob)
    with tarfile.open(sdk) as archive:
        archive.extractall(work, filter='data')
    native = work / 'native'
    subprocess.run(['cmake', '-S', str(HERE), '-B', str(native),
                    '-DSDK_C:PATH=' + (work / 'lzma-4.65/C').as_posix()], check=True)
    subprocess.run(['cmake', '--build', str(native), '--config', 'Release'], check=True)
    folder = output / 'OpenWrt-C20-ISP-8-to-16-Windows'
    folder.mkdir(exist_ok=False)
    for name in ['convert_openwrt.py', 'Convert-OpenWrt-16MB.cmd', 'lzma_known_size.c',
                 'CMakeLists.txt', 'README.txt', 'COPYING']:
        shutil.copy2(HERE / name, folder / name)
    shutil.copy2(HERE.parent / 'c20_isp_16m.py', folder / 'c20_isp_16m.py')
    shutil.copy2(native / 'Release/lzma-known-size.exe', folder / 'lzma-known-size.exe')
    hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.iterdir() if p.is_file()}
    (folder / 'bundle-sha256.json').write_text(json.dumps({'sha256': hashes}, indent=2) + '\n', encoding='utf-8')
    bundle = output / (folder.name + '.zip')
    with zipfile.ZipFile(bundle, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(folder.iterdir()):
            archive.write(path, folder.name + '/' + path.name)
    (output / (bundle.name + '.sha256')).write_text(
        hashlib.sha256(bundle.read_bytes()).hexdigest() + '  ' + bundle.name + '\n', encoding='ascii')
    print(bundle)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    build(args.work.resolve(), args.output.resolve())
