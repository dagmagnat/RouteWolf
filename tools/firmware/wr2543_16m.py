#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Experimental TL-WR2543ND v1 16 MiB conversion. No automatic flashing."""
import argparse
import copy
import hashlib
import json
import lzma
from pathlib import Path
import struct
import subprocess
import tempfile
import urllib.request
import zlib

from c20_isp_16m import Fdt, Node, cells, require, sha

BASES = {
    '23.05.6': '8fda2f4b11f9d2cb2e267db60eafcf2793c310a124deddf2f81fc6d291cf0179',
    '24.10.8': 'a9e9ba0be498a38e462774337903823e0af0ca2e5d77200fbafbdd9e3d0be1fa',
}
SALT = bytes.fromhex('dcd73aa5c39598fbddf9e7f40eae4738')
BOOT_SIZE, ART_START, HIGH_START, FLASH_SIZE = 0x20000, 0x7f0000, 0x800000, 0x1000000
LOW_SIZE = ART_START - BOOT_SIZE
LOGICAL_SIZE = LOW_SIZE + FLASH_SIZE - HIGH_START
HEADER_MAX = 0xfc0000  # upstream 16Mlzma layout, with its normal 64 KiB reserve


def base_url(version):
    require(version in BASES, 'Unsupported release')
    return (f'https://archive.openwrt.org/releases/{version}/targets/ath79/generic/'
            f'openwrt-{version}-ath79-generic-tplink_tl-wr2543-v1-squashfs-sysupgrade.bin')


def check_md5(data):
    require(len(data) >= 512 and data[:4] == b'\x01\0\0\0', 'Not a TP-Link v1 image')
    require(struct.unpack_from('>I', data, 0x40)[0] == 0x25430001, 'Wrong hardware ID')
    buf = bytearray(data)
    stored = bytes(buf[0x4c:0x5c])
    buf[0x4c:0x5c] = SALT
    require(hashlib.md5(buf).digest() == stored, 'TP-Link v1 MD5 mismatch')


def strip_trailers(image):
    metadata = None
    while image[-16:-12] == b'FWx0':
        _, crc, kind, size = struct.unpack('>IIB3xI', image[-16:])
        require(16 <= size <= len(image), 'Invalid fwtool trailer')
        require(crc == zlib.crc32(image[:-16]) ^ 0xffffffff, 'fwtool CRC mismatch')
        if kind == 1:
            require(image[-size:-size+8] == b'\0' * 8, 'Unknown metadata format')
            metadata = json.loads(image[-size+8:-16])
        image = image[:-size]
    check_md5(image)
    return image, metadata


def append_metadata(payload, metadata):
    check_md5(payload)
    body = b'\0' * 8 + (json.dumps(metadata, separators=(',', ':')) + '\n').encode()
    data = payload + body
    return data + struct.pack('>IIB3xI', 0x46577830, zlib.crc32(data) ^ 0xffffffff, 1, len(body) + 16)


def find_dtb(raw):
    matches, pos = [], 0
    while True:
        pos = raw.find(cells(0xd00dfeed), pos)
        if pos < 0: break
        if pos + 40 <= len(raw):
            size = struct.unpack_from('>I', raw, pos + 4)[0]
            if 40 <= size <= 65536 and pos + size == len(raw):
                tree = Fdt(raw[pos:])
                if tree.root.props.get('compatible', b'').startswith(b'tplink,tl-wr2543-v1\0'):
                    matches.append((pos, tree))
        pos += 4
    require(len(matches) == 1, 'Expected one appended WR2543 v1 DTB')
    return matches[0]


def make_tree(original):
    tree = copy.deepcopy(original)
    tree.root.props['model'] = b'TP-Link TL-WR2543ND v1 16M experimental\0'
    parts = next(n for n in tree.root.walk() if n.name == 'partitions'
                 and any(c.props.get('label') == b'art\0' for c in n.children))
    actual = {n.props['label'].rstrip(b'\0').decode(): struct.unpack('>II', n.props['reg']) for n in parts.children}
    require(actual == {'u-boot': (0, BOOT_SIZE), 'firmware': (BOOT_SIZE, LOW_SIZE),
                       'art': (ART_START, 0x10000)}, 'Unexpected original flash layout')
    handles = [struct.unpack('>I', n.props['phandle'])[0] for n in tree.root.walk() if 'phandle' in n.props]
    low_handle = max(handles) + 1
    low = next(n for n in parts.children if n.props.get('label') == b'firmware\0')
    low.props.pop('compatible')
    low.props.update(label=b'firmware-low\0', phandle=cells(low_handle))
    high = Node('partition@800000', {'label': b'firmware-high\0',
                'reg': cells(HIGH_START, FLASH_SIZE - HIGH_START), 'phandle': cells(low_handle+1)})
    parts.children.append(high)
    logical = Node('partition@0', {'compatible': b'tplink,firmware\0',
                   'label': b'firmware\0', 'reg': cells(0, LOGICAL_SIZE)})
    tree.root.children.append(Node('firmware-concat', {'compatible': b'mtd-concat\0',
        'devices': low.props['phandle'] + high.props['phandle']}, [Node('partitions', {
        'compatible': b'fixed-partitions\0', '#address-cells': cells(1), '#size-cells': cells(1)}, [logical])]))
    validate_tree(tree)
    return tree


def validate_tree(tree):
    nodes = list(tree.root.walk())
    physical = next(n for n in nodes if n.name == 'partitions'
                    and any(c.props.get('label') == b'firmware-low\0' for c in n.children))
    expected = {'u-boot': (0, BOOT_SIZE), 'firmware-low': (BOOT_SIZE, LOW_SIZE),
                'art': (ART_START, 0x10000), 'firmware-high': (HIGH_START, FLASH_SIZE-HIGH_START)}
    actual = {n.props['label'].rstrip(b'\0').decode(): struct.unpack('>II', n.props['reg']) for n in physical.children}
    require(actual == expected, 'Physical flash layout changed')
    for label in ('u-boot', 'art'):
        require('read-only' in next(n for n in physical.children if n.props['label'] == label.encode()+b'\0').props,
                'Protected area is writable')
    low, high = (next(n for n in physical.children if n.props['label'] == label) for label in
                 [b'firmware-low\0', b'firmware-high\0'])
    require('compatible' not in low.props and 'compatible' not in high.props, 'Physical split parser enabled')
    concat = next(n for n in nodes if n.props.get('compatible') == b'mtd-concat\0')
    require(concat.props['devices'] == low.props['phandle'] + high.props['phandle'], 'Wrong concat order')
    logical = [n for n in nodes if n.props.get('label') == b'firmware\0']
    require(len(logical) == 1 and logical[0].props['reg'] == cells(0, LOGICAL_SIZE), 'Wrong logical capacity')


def make_payload(header, kernel, rootfs, maximum):
    roff = (512 + len(kernel) + 3) & ~3
    result = bytearray(b'\xff' * maximum)
    result[:512] = header
    result[512:512+len(kernel)] = kernel
    result[roff:roff+len(rootfs)] = rootfs
    end, mask = roff + len(rootfs), 4096 | 65536
    while mask:
        align = mask & -mask
        end = (end + align - 1) & ~(align - 1)
        for bit in (4096, 65536):
            if end % bit == 0: mask &= ~bit
        result[end:end+4] = b'\xde\xad\xc0\xde'
        end += 4
    require(end <= maximum, 'Payload too large')
    result = result[:end]
    struct.pack_into('>5I', result, 0x7c, maximum, 512, len(kernel), roff, len(rootfs))
    result[0x4c:0x5c] = SALT
    result[0x4c:0x5c] = hashlib.md5(result).digest()
    check_md5(result)
    return bytes(result)


def prepare(source, out, encoder, version):
    original = source.read_bytes()
    require(sha(original) == BASES[version], 'Not the pinned official WR2543 source image')
    payload, metadata = strip_trailers(original)
    require(metadata and metadata['version']['version'] == version, 'Wrong source metadata')
    require('tplink,tl-wr2543-v1' in metadata['supported_devices'], 'Wrong device metadata')
    off, size, roff, rsize = struct.unpack_from('>4I', payload, 0x80)
    kernel, rootfs = payload[off:off+size], payload[roff:roff+rsize]
    require(rootfs[:4] == b'hsqs', 'Missing official SquashFS')
    require(make_payload(payload[:512], kernel, rootfs, 0x7c0000) == payload, 'Packer does not reproduce original')
    raw = lzma.decompress(kernel, format=lzma.FORMAT_ALONE)
    pos, tree = find_dtb(raw)
    require(b'mtd-concat\0' in raw[:pos], 'Official kernel lacks concat driver')
    dtb = make_tree(tree).encode()
    new_raw = raw[:pos] + dtb
    prop, dictionary = struct.unpack_from('<BI', kernel)
    require(dictionary > 0 and not dictionary & (dictionary-1), 'Invalid dictionary')
    with tempfile.TemporaryDirectory() as name:
        plain, encoded = Path(name)/'kernel.raw', Path(name)/'kernel.lzma'
        plain.write_bytes(new_raw)
        subprocess.run([str(encoder), 'e', str(plain), str(encoded), f'-lc{prop%9}',
                        f'-lp{prop//9%5}', f'-pb{prop//45}', f'-d{dictionary.bit_length()-1}'],
                       check=True, capture_output=True)
        new_kernel = encoded.read_bytes()
    require(struct.unpack_from('<Q', new_kernel, 5)[0] == len(new_raw), 'Need known-size LZMA')
    require(lzma.decompress(new_kernel, format=lzma.FORMAT_ALONE) == new_raw, 'Compression roundtrip failed')
    require(len(new_kernel)+512 < LOW_SIZE, 'Kernel crosses protected ART area')
    modified = make_payload(payload[:512], new_kernel, rootfs, HEADER_MAX)
    metadata['wr2543_16m'] = {'experimental': True, 'physical_flash_size': FLASH_SIZE,
        'art_original_offset': ART_START, 'source_sha256': BASES[version]}
    upgrade = append_metadata(modified, metadata)
    require(strip_trailers(upgrade)[0] == modified, 'Metadata roundtrip failed')
    out.mkdir(parents=True, exist_ok=True)
    name = f'openwrt-{version}-tl-wr2543nd-v1-16m-UNTESTED-sysupgrade.bin'
    for filename, blob in [(name, upgrade), ('firmware-16m-payload.bin', modified),
        ('kernel-16m.lzma', new_kernel), ('rootfs-official.squashfs', rootfs), ('device-16m.dtb', dtb)]:
        (out/filename).write_bytes(blob)
    (out/'sysupgrade-metadata.json').write_text(json.dumps(metadata, separators=(',', ':'))+'\n', encoding='utf-8')
    (out/(name+'.sha256')).write_text(sha(upgrade)+'  '+name+'\n', encoding='ascii')
    report = {'version': version, 'source_sha256': BASES[version], 'sysupgrade_file': name,
        'sysupgrade_sha256': sha(upgrade), 'payload_sha256': sha(modified), 'size': len(upgrade),
        'kernel_code_unchanged': True, 'rootfs_unchanged': True, 'art_offset_unchanged': True,
        'logical_firmware_size': LOGICAL_SIZE, 'header_maximum': HEADER_MAX,
        'hardware_tested': False, 'bootloader_16m_compatibility_tested': False,
        'for_physical_16m_chip_only': True, 'automatic_flashing': False}
    (out/'build-report.json').write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')
    print(json.dumps(report, indent=2))


def assemble(read1, read2, payload_path, output):
    require(read1.resolve() != read2.resolve(), 'Need two independent reads')
    require(output.resolve() not in (read1.resolve(), read2.resolve()), 'Cannot overwrite original reads')
    a, b = read1.read_bytes(), read2.read_bytes()
    require(len(a) == len(b) == HIGH_START, 'Need original 8 MiB reads')
    require(a[:BOOT_SIZE] == b[:BOOT_SIZE] and a[ART_START:] == b[ART_START:], 'Protected reads differ')
    # Live overlay may change between SSH reads; it is never used in this image.
    require(b'U-Boot' in a[:BOOT_SIZE], 'Missing original bootloader')
    require(all(struct.unpack_from('>I', x, BOOT_SIZE+0x40)[0] == 0x25430001 for x in (a,b)), 'Wrong original board')
    require(len(set(a[ART_START+0x1000:ART_START+0x1440])) > 8, 'Missing radio calibration')
    payload = payload_path.read_bytes()
    check_md5(payload)
    require(len(payload) <= HEADER_MAX, 'Oversized payload')
    require(struct.unpack_from('>I', payload, 0x7c)[0] == HEADER_MAX, 'Not a 16 MiB payload')
    off, size = struct.unpack_from('>II', payload, 0x80)
    require(off == 512 and off + size < LOW_SIZE, 'Kernel crosses ART area')
    _, tree = find_dtb(lzma.decompress(payload[off:off+size], format=lzma.FORMAT_ALONE))
    validate_tree(tree)
    result = bytearray(b'\xff' * FLASH_SIZE)
    result[:BOOT_SIZE] = a[:BOOT_SIZE]
    result[ART_START:HIGH_START] = a[ART_START:]
    result[BOOT_SIZE:BOOT_SIZE+min(len(payload),LOW_SIZE)] = payload[:LOW_SIZE]
    if len(payload) > LOW_SIZE: result[HIGH_START:HIGH_START+len(payload)-LOW_SIZE] = payload[LOW_SIZE:]
    require(len(result) == FLASH_SIZE and result[:BOOT_SIZE] == a[:BOOT_SIZE]
            and result[ART_START:HIGH_START] == a[ART_START:], 'Protected mapping changed')
    require(bytes(result[BOOT_SIZE:ART_START]+result[HIGH_START:])[:len(payload)] == payload, 'Concat mapping failed')
    require(not output.exists(), 'Refusing to overwrite an existing image')
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(result)
    report = {'image_sha256': sha(result), 'image_size': len(result),
        'protected_reads_identical': True, 'full_live_reads_identical': a == b,
        'boot_and_art_preserved': True, 'contains_private_device_data': True,
        'programmer_only': True, 'hardware_tested': False, 'bootloader_16m_compatibility_tested': False}
    output.with_suffix('.json').write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')
    output.with_suffix('.sha256').write_text(sha(result)+'  '+output.name+'\n', encoding='ascii')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    p = commands.add_parser('download')
    p.add_argument('--version', choices=BASES, required=True)
    p.add_argument('--output', type=Path, required=True)
    p = commands.add_parser('prepare')
    p.add_argument('--version', choices=BASES, required=True)
    p.add_argument('--source', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--lzma-tool', type=Path, required=True)
    p = commands.add_parser('assemble')
    for flag in ('read1','read2','payload','output'): p.add_argument('--'+flag, type=Path, required=True)
    args = parser.parse_args()
    if args.command == 'prepare': prepare(args.source, args.out, args.lzma_tool, args.version)
    elif args.command == 'assemble': assemble(args.read1, args.read2, args.payload, args.output)
    else:
        data = urllib.request.urlopen(base_url(args.version), timeout=120).read()
        require(sha(data) == BASES[args.version], 'Official source checksum mismatch')
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(data)
