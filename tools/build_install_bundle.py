#!/usr/bin/env python3
"""Build/verify the immutable compact installer without package snapshots/history."""
import argparse
import hashlib
import json
from pathlib import Path
import build_release as release

ROOT = release.ROOT
NAME = 'routewolf-install-v60-r102.tar.gz'
POINTER = ROOT / 'releases/install-current.manifest'
MANIFEST = ROOT / 'releases/install-v60-r102.manifest'


def files():
    paths = [ROOT / name for name in ('install.sh', 'install-beta.sh', 'routewolf-install.sh', 'routewolf-uninstall.sh',
             'update.sh', 'project-entrypoint.sh', 'version')]
    for folder in ('runtime', 'lists', 'luci-app-routewolf', 'subscription', 'platforms'):
        paths.extend(p for p in (ROOT / folder).rglob('*') if p.is_file() and '__pycache__' not in p.parts)
    base = dict(line.split('=', 1) for line in release.MANIFEST.read_text().splitlines())
    paths.extend([release.MANIFEST, ROOT / 'releases' / base['archive'], release.MAINTENANCE])
    result = {}
    for path in paths:
        if path.is_symlink():
            raise ValueError('Installer sources must not contain symlinks: ' + str(path))
        content = path.read_bytes()
        if path.suffix not in ('.gz', '.ipk', '.apk', '.adb', '.webp', '.png'):
            content = content.replace(b'\r\n', b'\n')
        result[path.relative_to(ROOT).as_posix()] = content
    return result


def staging_kib(contents):
    dirs = {str(parent) for name in contents for parent in Path(name).parents}
    return sum(max(4, ((len(data) + 4095) // 4096) * 4) for data in contents.values()) + len(dirs) * 4 + 512


def verify():
    content = files()
    fields = dict(line.split('=', 1) for line in MANIFEST.read_text().splitlines())
    archive = ROOT / 'releases' / NAME
    assert fields['format'] == '1' and fields['archive'] == NAME
    assert int(fields['bytes']) == archive.stat().st_size <= 2097152
    assert fields['sha256'] == hashlib.sha256(archive.read_bytes()).hexdigest()
    assert int(fields['staging_kib']) == staging_kib(content) <= 8192
    assert POINTER.read_bytes() == MANIFEST.read_bytes()
    release.verify_archive(archive, content)
    assert not any(name.startswith(('packages/', 'docs/', 'tests/', 'tools/')) for name in content)
    assert sum(name.endswith('.tar.gz') for name in content) == 2
    print(json.dumps({'archive': NAME, 'bytes': archive.stat().st_size,
                      'unpacked_bytes': sum(map(len, content.values())), 'files': len(content),
                      'staging_kib': staging_kib(content), 'source_matches': True}))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    output = ROOT / 'releases' / NAME
    if args.check or output.exists():
        verify()
        return
    contents = files()
    data = release.archive_content(contents)
    assert len(data) <= 2097152 and staging_kib(contents) <= 8192
    output.write_bytes(data)
    fields = f'format=1\narchive={NAME}\nsha256={hashlib.sha256(data).hexdigest()}\nbytes={len(data)}\nstaging_kib={staging_kib(contents)}\n'
    MANIFEST.write_text(fields, encoding='ascii', newline='\n')
    POINTER.write_bytes(MANIFEST.read_bytes())
    verify()


if __name__ == '__main__':
    main()
