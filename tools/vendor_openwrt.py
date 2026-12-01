#!/usr/bin/env python3
"""Snapshot exact OpenWrt 23.05.6 dependencies; retain upstream signed indexes.

Run on a development computer, never on the router. No package is rebuilt.
Every official IPK is checked against SHA256sum in its original index.
"""
import concurrent.futures
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import tarfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / 'packages/openwrt-23.05.6'
HOSTS = ('https://archive.openwrt.org/releases/23.05.6/',
         'https://mirror-03.infra.openwrt.org/releases/23.05.6/')
TARGETS = {'ramips/mt76x8': 'mipsel_24kc', 'ramips/mt7620': 'mipsel_24kc',
           'ath79/generic': 'mips_24kc'}
SEEDS = '''dnsmasq-full ip-full ip-tiny nftables kmod-nft-core kmod-nft-nat
wireguard-tools kmod-wireguard luci-proto-wireguard openvpn-openssl kmod-tun
luci-app-openvpn openvpn-easy-rsa curl ca-bundle ca-certificates wget-ssl
luci luci-i18n-base-ru luci-i18n-firewall-ru luci-compat jsonfilter resolveip
unzip tar kmod-inet-diag stubby dnscrypt-proxy2 sing-box xray-core'''.split()


def download(urls):
    error = None
    for attempt in range(4):
        for url in urls:
            try:
                req = urllib.request.Request(url, headers={'User-Agent': 'RouteWolf package snapshot'})
                return urllib.request.urlopen(req, timeout=35).read(), url
            except Exception as exc:
                error = exc
        time.sleep(attempt + 1)
    raise RuntimeError(f'{urls}: {error}')


def official(path):
    local = DEST / path
    if not local.exists():
        data, _ = download([host + path for host in HOSTS])
        local.parent.mkdir(parents=True, exist_ok=True)
        local.write_bytes(data)
    return local.read_bytes()


def parse_index(data, feed):
    result = []
    for block in gzip.decompress(data).decode().strip().split('\n\n'):
        fields = {}
        for line in block.splitlines():
            if line and not line[0].isspace() and ': ' in line:
                key, value = line.split(': ', 1)
                fields[key] = value
        if 'Package' in fields:
            fields['_feed'] = feed
            result.append(fields)
    return result


def control(data):
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as outer:
        member = next(m for m in outer if m.name.lstrip('./') == 'control.tar.gz')
        with tarfile.open(fileobj=io.BytesIO(outer.extractfile(member).read()), mode='r:gz') as inner:
            member = next(m for m in inner if m.name.lstrip('./') == 'control')
            return dict(line.split(': ', 1) for line in inner.extractfile(member).read().decode().splitlines()
                        if ': ' in line and not line[0].isspace())


def main():
    DEST.mkdir(parents=True, exist_ok=True)
    api_url = 'https://api.github.com/repos/Slava-Shchipunov/awg-openwrt/releases/tags/v23.05.6'
    metadata, _ = download([api_url])
    assets = {a['name']: a for a in json.loads(metadata)['assets']}
    selected, profiles, awg_records = {}, {}, []
    feeds_cache = {}
    for target, arch in TARGETS.items():
        info = json.loads(official(f'targets/{target}/profiles.json'))
        k = info['linux_kernel']
        kernel = f"{k['version']}-{k['release']}-{k['vermagic']}"
        feeds = [f'targets/{target}/packages', f'targets/{target}/kmods/{kernel}'] + [f'packages/{arch}/{f}' for f in ('base', 'luci', 'packages', 'routing', 'telephony')]
        records = []
        for feed in feeds:
            if feed not in feeds_cache:
                data = official(feed + '/Packages.gz')
                official(feed + '/Packages.sig')
                feeds_cache[feed] = parse_index(data, feed)
            records.extend(feeds_cache[feed])
        by_name = {r['Package']: r for r in records}
        providers = {}
        for r in records:
            for name in r.get('Provides', '').split(','):
                providers.setdefault(name.strip().split(' ')[0], r)
        pending = list(SEEDS)
        awg_control = {}
        for pkg in ('kmod-amneziawg', 'amneziawg-tools', 'luci-proto-amneziawg'):
            name = f'{pkg}_v23.05.6_{arch}_{target.replace("/", "_")}.ipk'
            asset = assets[name]
            path = DEST / 'awg' / name
            if not path.exists():
                data, _ = download([asset['browser_download_url']])
                path.parent.mkdir(exist_ok=True)
                path.write_bytes(data)
            data = path.read_bytes()
            digest = hashlib.sha256(data).hexdigest()
            if asset.get('digest') and asset['digest'] != 'sha256:' + digest:
                raise ValueError('AWG digest mismatch: ' + name)
            fields = control(data)
            awg_control[pkg] = fields
            pending += [d.strip() for d in fields.get('Depends', '').split(',') if d.strip()]
            awg_records.append({'path': 'awg/' + name, 'sha256': digest,
                                'source': asset['browser_download_url'], 'control': fields})
        seen = set()
        while pending:
            dep = pending.pop()
            alternatives = [re.sub(r'\s*\(.*', '', d.strip()) for d in dep.split('|')]
            # Toolchain libraries and kernel are part of the flashed image.
            # They are not upgrade candidates and have no feed IPKs here.
            if alternatives[0] in ('kernel', 'libc', 'libgcc', 'libpthread', 'librt'):
                continue
            name = next((d for d in alternatives if d in by_name or d in providers or d in awg_control), None)
            if name is None:
                raise ValueError(f'Unresolved dependency {dep!r} for {target}')
            if name in seen or name in awg_control:
                continue
            seen.add(name)
            record = by_name.get(name) or providers[name]
            if record['Package'] == 'kernel':
                continue
            path = record['_feed'] + '/' + record['Filename']
            selected[path] = record
            pending += [d.strip() for d in record.get('Depends', '').split(',') if d.strip()]
        board_profiles = {k: v.get('supported_devices', []) for k, v in info['profiles'].items()
                          if k in ('xiaomi_mi-router-4c', 'xiaomi_miwifi-mini', 'xiaomi_aiot-ac2350')}
        awg_kernel = re.search(r'kernel \(=\s*([^)]+)\)', awg_control['kmod-amneziawg']['Depends']).group(1)
        if awg_kernel != kernel:
            raise ValueError(f'AWG kernel mismatch: {target}: {awg_kernel} != {kernel}')
        profiles[target] = {'architecture': arch, 'kernel': kernel, 'devices': board_profiles,
                            'packages': sorted(seen), 'feeds': feeds}
        print(target, len(seen), 'packages, kernel', kernel, flush=True)

    def fetch(item):
        path, record = item
        data = official(path)
        digest = hashlib.sha256(data).hexdigest()
        if digest != record['SHA256sum']:
            (DEST / path).unlink()
            raise ValueError('Official IPK digest mismatch: ' + path)
        return {'path': path, 'sha256': digest, 'source': HOSTS[0] + path,
                'package': record['Package'], 'version': record['Version']}

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        packages = list(pool.map(fetch, sorted(selected.items())))
    manifest = {'release': '23.05.6', 'profiles': profiles, 'packages': packages + awg_records,
                'note': 'Original OpenWrt Packages.gz and Packages.sig are preserved without modification.'}
    (DEST / 'manifest.json').write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
    print('Verified', len(packages), 'official IPKs and', len(awg_records), 'AWG IPKs', flush=True)


if __name__ == '__main__':
    main()
