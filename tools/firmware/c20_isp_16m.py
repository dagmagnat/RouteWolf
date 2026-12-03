#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Experimental C20 ISP 16 MiB image, using a pinned official OpenWrt kernel/rootfs.

No machine code, module ABI, GPIO, network configuration or calibration changes.
The appended DTB is rebuilt; original boot/factory offsets stay put.
24.10.8 additionally gets a verified CGI timeout fix in its SquashFS.
Owner dumps are consumed locally by assemble(), never needed by the CI job.
"""
import argparse
import copy
import hashlib
import json
import lzma
import os
import stat
from pathlib import Path
import struct
import subprocess
import tempfile
import urllib.request
import zlib

BASES = {
    '23.05.6': 'c7ae92c2755818a9189c4c7255c3060f15f587df25450323e9eff0178c71b8aa',
    '24.10.8': '00e365818b8e6ff78e4e95a49297294eea43af23c8d7a8d54566fd9e38adb35a',
}
BASE_SHA256 = BASES['23.05.6']  # compatibility for existing callers

def base_url(version):
    require(version in BASES, 'Unsupported OpenWrt release')
    return (f'https://archive.openwrt.org/releases/{version}/targets/ramips/mt76x8/'
            f'openwrt-{version}-ramips-mt76x8-tplink_archer-c20-v4-squashfs-sysupgrade.bin')
SALT = bytes.fromhex('dcd73aa5c39598fbdcf9e7f40eae4737')
LOW_START, LOW_SIZE = 0x20000, 0x7a0000
FACTORY_START, HIGH_START, FLASH_SIZE = 0x7c0000, 0x800000, 0x1000000
LOGICAL_SIZE = LOW_SIZE + FLASH_SIZE - HIGH_START


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def cells(*values):
    return struct.pack('>' + 'I' * len(values), *values)


class Node:
    def __init__(self, name, props=None, children=None):
        self.name, self.props, self.children = name, props or {}, children or []

    def child(self, name):
        return next(n for n in self.children if n.name == name)

    def walk(self):
        yield self
        for node in self.children:
            yield from node.walk()


class Fdt:
    def __init__(self, blob):
        h = struct.unpack_from('>10I', blob)
        require(h[0] == 0xd00dfeed and h[1] == len(blob), 'Invalid DTB length/magic')
        require(h[5:7] == (17, 16), 'Unexpected FDT version')
        self.reserve, self.cpu = blob[h[4]:h[2]], h[7]
        strings, self.root = blob[h[3]:h[3] + h[8]], None
        pos, stack = h[2], []
        while pos < h[2] + h[9]:
            token = struct.unpack_from('>I', blob, pos)[0]
            pos += 4
            if token == 1:
                end = blob.index(0, pos)
                node = Node(blob[pos:end].decode())
                if stack:
                    stack[-1].children.append(node)
                else:
                    require(self.root is None, 'Multiple FDT roots')
                    self.root = node
                stack.append(node)
                pos = (end + 4) & ~3
            elif token == 2:
                stack.pop()
            elif token == 3:
                size, nameoff = struct.unpack_from('>II', blob, pos)
                pos += 8
                name = strings[nameoff:strings.index(0, nameoff)].decode()
                require(name not in stack[-1].props, 'Duplicate FDT property')
                stack[-1].props[name] = blob[pos:pos + size]
                pos = (pos + size + 3) & ~3
            elif token == 4:
                continue
            elif token == 9:
                require(not stack, 'Unclosed FDT node')
                break
            else:
                raise ValueError('Unknown FDT token')
        require(self.root is not None, 'Missing FDT root')

    def encode(self):
        strings, names = bytearray(), {}
        for node in self.root.walk():
            for name in node.props:
                if name not in names:
                    names[name] = len(strings)
                    strings.extend(name.encode() + b'\0')

        def pad(data):
            return data + b'\0' * (-len(data) % 4)

        def emit(node):
            data = cells(1) + pad(node.name.encode() + b'\0')
            for name, value in node.props.items():
                data += cells(3, len(value), names[name]) + pad(value)
            return data + b''.join(emit(c) for c in node.children) + cells(2)

        structure = emit(self.root) + cells(9)
        structoff = 40 + len(self.reserve)
        stringoff = structoff + len(structure)
        return cells(0xd00dfeed, stringoff + len(strings), structoff, stringoff,
                     40, 17, 16, self.cpu, len(strings), len(structure)) + self.reserve + structure + strings


def find_dtb(raw):
    candidates, pos = [], 0
    while True:
        pos = raw.find(cells(0xd00dfeed), pos)
        if pos < 0:
            break
        if pos + 40 <= len(raw):
            size = struct.unpack_from('>I', raw, pos + 4)[0]
            if 40 <= size <= 65536 and pos + size == len(raw):
                tree = Fdt(raw[pos:])
                if tree.root.props.get('compatible', b'').startswith(b'tplink,archer-c20-v4\0'):
                    candidates.append((pos, tree))
        pos += 4
    require(len(candidates) == 1, 'Expected one appended official C20 v4 DTB')
    return candidates[0]


def make_tree(tree):
    tree = copy.deepcopy(tree)
    tree.root.props['model'] = b'Archer C20 ISP v5 16M\0'
    parts = next(n for n in tree.root.walk() if n.name == 'partitions'
                 and any(c.props.get('label') == b'firmware\0' for c in n.children))
    expected = {'boot': (0, 0x20000), 'firmware': (LOW_START, LOW_SIZE),
                'config': (0x7c0000, 0x10000), 'factory': (0x7d0000, 0x30000)}
    actual = {n.props['label'].rstrip(b'\0').decode(): struct.unpack('>II', n.props['reg'])
              for n in parts.children}
    require(actual == expected, 'Unexpected original flash partitions')
    # Keep factory phandles, EEPROM offsets and nvmem MAC cell untouched.
    handles = [struct.unpack('>I', n.props['phandle'])[0] for n in tree.root.walk() if 'phandle' in n.props]
    low_handle = max(handles) + 1
    high_handle = low_handle + 1
    low = next(n for n in parts.children if n.props.get('label') == b'firmware\0')
    low.props.pop('compatible')  # prevent a second rootfs split on the physical part
    low.props.update(label=b'firmware-low\0', phandle=cells(low_handle))
    parts.children.append(Node('partition@800000', {
        'label': b'firmware-high\0', 'reg': cells(HIGH_START, FLASH_SIZE - HIGH_START),
        'phandle': cells(high_handle)}))
    logical = Node('partition@0', {'compatible': b'tplink,firmware\0',
                   'label': b'firmware\0', 'reg': cells(0, LOGICAL_SIZE)})
    concat_parts = Node('partitions', {'compatible': b'fixed-partitions\0',
                        '#address-cells': cells(1), '#size-cells': cells(1)}, [logical])
    tree.root.children.append(Node('firmware-concat', {'compatible': b'mtd-concat\0',
                              'devices': cells(low_handle, high_handle)}, [concat_parts]))
    validate_tree(tree)
    return tree


def validate_tree(tree):
    nodes = list(tree.root.walk())
    physical = next(n for n in nodes if n.name == 'partitions'
                    and any(c.props.get('label') == b'firmware-low\0' for c in n.children))
    ranges = []
    for node in physical.children:
        start, size = struct.unpack('>II', node.props['reg'])
        require(start % 65536 == 0 and size % 65536 == 0, 'Unaligned physical partition')
        ranges.append((start, start + size, node.props['label']))
    ranges.sort()
    require(ranges[0][0] == 0 and ranges[-1][1] == FLASH_SIZE, 'Flash capacity mismatch')
    require(all(a[1] == b[0] for a, b in zip(ranges, ranges[1:])), 'Partition overlap/gap')
    for name, expected in [('boot', (0, 0x20000)), ('config', (0x7c0000, 0x10000)),
                           ('factory', (0x7d0000, 0x30000))]:
        node = next(n for n in physical.children if n.props.get('label') == name.encode() + b'\0')
        require(node.props['reg'] == cells(*expected) and 'read-only' in node.props,
                'Original protected partition changed')
    require(sum(n.props.get('label') == b'firmware\0' for n in nodes) == 1, 'Duplicate logical firmware')
    low, high = (next(n for n in nodes if n.props.get('label') == name) for name in
                 [b'firmware-low\0', b'firmware-high\0'])
    concat = next(n for n in nodes if n.props.get('compatible') == b'mtd-concat\0')
    require(concat.props['devices'] == low.props['phandle'] + high.props['phandle'], 'Concat order wrong')
    require('compatible' not in low.props and 'compatible' not in high.props, 'Physical firmware parsed twice')
    logical = next(n for n in nodes if n.props.get('label') == b'firmware\0')
    require(logical.props['reg'] == cells(0, LOGICAL_SIZE), 'Wrong logical firmware capacity')
    require(low.props['reg'] == cells(LOW_START, LOW_SIZE)
            and high.props['reg'] == cells(HIGH_START, FLASH_SIZE - HIGH_START), 'Wrong physical firmware ranges')


def strip_trailers(image):
    while image[-16:-12] == b'FWx0':
        size = struct.unpack_from('>I', image, len(image) - 4)[0]
        require(16 <= size <= len(image), 'Invalid fwtool trailer')
        stored = struct.unpack_from('>I', image, len(image) - 12)[0]
        require(stored == (zlib.crc32(image[:-16]) ^ 0xffffffff), 'fwtool trailer CRC mismatch')
        image = image[:-size]
    check_md5(image)
    return image


def extract_metadata(image):
    # Official images are SHA-pinned before this is called. Check each trailer,
    # including the CRC over the preceding image, rather than copying a signature.
    strip_trailers(image)
    while image[-16:-12] == b'FWx0':
        _, _, kind, size = struct.unpack('>IIB3xI', image[-16:])
        if kind == 1:
            require(image[-size:-size + 8] == b'\0' * 8, 'Unknown metadata format')
            return json.loads(image[-size + 8:-16])
        image = image[:-size]
    raise ValueError('Missing official metadata')


def append_metadata(payload, metadata):
    check_md5(payload)
    body = b'\0' * 8 + (json.dumps(metadata, separators=(',', ':')) + '\n').encode()
    require(len(body) <= 30 * 1024, 'Metadata too large')
    data = payload + body
    return data + struct.pack('>IIB3xI', 0x46577830, zlib.crc32(data) ^ 0xffffffff, 1, len(body) + 16)


def check_md5(image):
    buf = bytearray(image)
    stored = bytes(buf[0x40:0x50])
    buf[0x40:0x50] = SALT
    require(hashlib.md5(buf).digest() == stored, 'TP-Link payload MD5 mismatch')


def make_payload(header, kernel, rootfs, size):
    roff = (512 + len(kernel) + 3) & ~3
    result = bytearray(b'\xff' * size)
    result[:512] = header
    result[512:512 + len(kernel)] = kernel
    result[roff:roff + len(rootfs)] = rootfs
    end = roff + len(rootfs)
    mask = 4096 | 65536
    while mask:
        align = mask & -mask
        end = (end + align - 1) & ~(align - 1)
        for bit in (4096, 65536):
            if end % bit == 0:
                mask &= ~bit
        result[end:end + 4] = b'\xde\xad\xc0\xde'
        end += 4
    require(end <= size, 'Firmware exceeds partition')
    result = result[:end]
    struct.pack_into('>5I', result, 0x70, size, 512, len(kernel), roff, len(rootfs))
    result[0x40:0x50] = SALT
    result[0x40:0x50] = hashlib.md5(result).digest()
    check_md5(result)
    return bytes(result)


def web_timeout_rootfs(rootfs):
    """Rebuild only 24.10.8 SquashFS with the measured CGI timeout fix.

    Needs Linux squashfs-tools and root to preserve /dev/console. Every existing
    file, symlink, uid/gid, mode and device number is checked after extraction;
    only uhttpd config and one first-boot script may differ.
    """
    require(os.name == 'posix' and os.geteuid() == 0, 'Rootfs customization needs Linux root')
    require(struct.unpack_from('<H', rootfs, 20)[0] == 4, 'Expected official XZ SquashFS')
    block_size, timestamp = struct.unpack_from('<I', rootfs, 12)[0], struct.unpack_from('<I', rootfs, 8)[0]
    script_name = 'etc/uci-defaults/99-c20-isp-web-timeout'
    script = (b'#!/bin/sh\n# Package updates on the tested 64 MiB C20 exceed the stock 60 s CGI limit.\n'
              b'uci -q set uhttpd.main.script_timeout=300\nuci -q commit uhttpd\nexit 0\n')

    def snapshot(root):
        result = {}
        for path in root.rglob('*'):
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                content = ('link', os.readlink(path))
            elif stat.S_ISREG(info.st_mode):
                content = ('file', sha(path.read_bytes()))
            elif stat.S_ISDIR(info.st_mode):
                content = ('dir',)
            else:
                content = ('special', info.st_rdev)
            result[path.relative_to(root).as_posix()] = (info.st_mode, info.st_uid, info.st_gid, content)
        return result

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        source, target = tmp / 'source.squashfs', tmp / 'custom.squashfs'
        before_dir, after_dir = tmp / 'before', tmp / 'after'
        source.write_bytes(rootfs)
        subprocess.run(['unsquashfs', '-no-progress', '-d', str(before_dir), str(source)],
                       check=True, stdout=subprocess.DEVNULL)
        before = snapshot(before_dir)
        config = before_dir / 'etc/config/uhttpd'
        data = config.read_bytes()
        import re
        updated, count = re.subn(rb"(option\s+script_timeout\s+)'?60'?", rb"\g<1>'300'", data)
        require(count == 1, 'Expected exactly one stock uhttpd timeout')
        config.write_bytes(updated)
        firstboot = before_dir / script_name
        require(not firstboot.exists(), 'First-boot path already exists')
        firstboot.write_bytes(script)
        firstboot.chmod(0o755)
        subprocess.run(['mksquashfs', str(before_dir), str(target), '-noappend', '-no-progress',
                        '-processors', '1', '-comp', 'xz', '-b', str(block_size),
                        '-mkfs-time', str(timestamp)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(['unsquashfs', '-no-progress', '-d', str(after_dir), str(target)],
                       check=True, stdout=subprocess.DEVNULL)
        after = snapshot(after_dir)
        require(after.keys() - before.keys() == {script_name} and not before.keys() - after.keys(),
                'Unexpected files added/removed from rootfs')
        require({name for name in before if before[name] != after[name]} == {'etc/config/uhttpd'},
                'Unexpected rootfs content or permission change')
        require((after_dir / 'etc/config/uhttpd').read_bytes() == updated
                and (after_dir / script_name).read_bytes() == script, 'Timeout fix failed to roundtrip')
        return target.read_bytes()


def prepare(source, out, lzma_tool, version='23.05.6', customize_web=True):
    original = source.read_bytes()
    require(version in BASES and sha(original) == BASES[version],
            f'Source is not the pinned official {version} C20 v4 image')
    metadata = extract_metadata(original)
    require(metadata['version']['version'] == version
            and metadata['version']['target'] == 'ramips/mt76x8'
            and 'tplink,archer-c20-v4' in metadata['supported_devices'], 'Wrong source metadata')
    payload = strip_trailers(original)
    off, size, roff, rsize = struct.unpack_from('>4I', payload, 0x74)
    kernel, rootfs = payload[off:off + size], payload[roff:roff + rsize]
    require(rootfs[:4] == b'hsqs', 'Missing official SquashFS')
    # Reconstruct the unmodified image first: header/alignment/EOF algorithm must match upstream exactly.
    require(make_payload(payload[:512], kernel, rootfs, LOW_SIZE) == payload,
            'Firmware packer does not reproduce the original payload')
    raw = lzma.decompress(kernel, format=lzma.FORMAT_ALONE)
    dtb_offset, old_tree = find_dtb(raw)
    require(b'mtd-concat\0' in raw[:dtb_offset], 'Concat driver not present in the official kernel')
    dtb = make_tree(old_tree).encode()
    validate_tree(Fdt(dtb))
    new_raw = raw[:dtb_offset] + dtb
    prop, dictionary = struct.unpack_from('<BI', kernel)
    lc, lp, pb = prop % 9, prop // 9 % 5, prop // 45
    # Use the same known-size/no-EOS SDK encoder as OpenWrt, not an XZ stream
    # with a forged size field. Old U-Boot LZMA decoders need this format.
    require(dictionary > 0 and dictionary & (dictionary - 1) == 0, 'Non-power-of-two dictionary')
    with tempfile.TemporaryDirectory() as tmp:
        plain, encoded = Path(tmp) / 'kernel.raw', Path(tmp) / 'kernel.lzma'
        plain.write_bytes(new_raw)
        subprocess.run([str(lzma_tool), 'e', str(plain), str(encoded), f'-lc{lc}', f'-lp{lp}',
                        f'-pb{pb}', f'-d{dictionary.bit_length() - 1}'], check=True, capture_output=True)
        new_kernel = encoded.read_bytes()
    require(struct.unpack_from('<Q', new_kernel, 5)[0] == len(new_raw), 'Encoder did not store the correct kernel size')
    require(lzma.decompress(new_kernel, format=lzma.FORMAT_ALONE) == new_raw, 'Kernel compression roundtrip failed')
    require(new_raw[:dtb_offset] == raw[:dtb_offset], 'Kernel machine code changed')
    require(512 + len(new_kernel) < LOW_SIZE, 'Kernel cannot cross the protected factory area')
    official_rootfs = rootfs
    web_fix = version == '24.10.8' and customize_web
    if web_fix:
        rootfs = web_timeout_rootfs(rootfs)
    modified = make_payload(payload[:512], new_kernel, rootfs, LOGICAL_SIZE)
    out.mkdir(parents=True, exist_ok=True)
    for name, data in [('firmware-16m-payload.bin', modified), ('kernel-16m.lzma', new_kernel),
                       ('rootfs-official.squashfs', official_rootfs), ('rootfs-16m.squashfs', rootfs), ('device-16m.dtb', dtb)]:
        (out / name).write_bytes(data)
    # Keep upstream board compatibility for migration from the tested 23.05.6
    # image, whose board_name is v4. This is ONLY for the modified ISP/16M unit.
    metadata['c20_isp_16m'] = {'experimental': True, 'physical_flash_size': FLASH_SIZE,
                              'protected_factory_start': FACTORY_START,
                              'source_sha256': BASES[version]}
    upgrade = append_metadata(modified, metadata)
    require(strip_trailers(upgrade) == modified, 'Sysupgrade metadata roundtrip failed')
    upgrade_name = f'openwrt-{version}-archer-c20-isp-v5-16m-EXPERIMENTAL-sysupgrade.bin'
    (out / upgrade_name).write_bytes(upgrade)
    (out / 'sysupgrade-metadata.json').write_text(json.dumps(metadata, separators=(',', ':')) + '\n', encoding='utf-8')
    (out / (upgrade_name + '.sha256')).write_text(sha(upgrade) + '  ' + upgrade_name + '\n', encoding='ascii')
    report = {'openwrt_version': version, 'base_sha256': BASES[version], 'payload_sha256': sha(modified), 'payload_size': len(modified),
              'logical_firmware_size': LOGICAL_SIZE, 'kernel_machine_code_unchanged': True,
              'rootfs_unchanged': rootfs == official_rootfs, 'factory_offsets_unchanged': True,
              'web_script_timeout_seconds': 300 if web_fix else 60,
              'rootfs_changes': ['etc/config/uhttpd', 'etc/uci-defaults/99-c20-isp-web-timeout'] if web_fix else [],
              'method': 'Repack pinned official kernel with modified DTB; optional web timeout fix is listed in rootfs_changes',
              'hardware_tested': False, 'raw_payload_programmer_only': True,
              'sysupgrade_file': upgrade_name, 'sysupgrade_sha256': sha(upgrade),
              'sysupgrade_size': len(upgrade), 'sysupgrade_hardware_tested': False}
    (out / 'build-report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, indent=2))


def assemble(dump, read2, payload_path, output):
    require(dump.resolve() != read2.resolve(), 'Specify two separate read files')
    require(output.resolve() not in (dump.resolve(), read2.resolve()), 'Cannot overwrite an original dump')
    a, b, payload = dump.read_bytes(), read2.read_bytes(), payload_path.read_bytes()
    require(len(a) == HIGH_START and a == b, 'Need two identical independent 8 MiB reads')
    require(b'U-Boot 1.1.3' in a[:LOW_START] and b'W25Q128BV' in a[:LOW_START], 'Unexpected original bootloader')
    require(a[0x7f0000:0x7f0002] == b'\x28\x76' and a[0x7f8000:0x7f8002] == b'\x10\x76',
            'Missing original EEPROM identifiers')
    check_md5(payload)
    require(struct.unpack_from('>I', payload, 0x70)[0] == LOGICAL_SIZE, 'Not a 16 MiB payload')
    off, size = struct.unpack_from('>II', payload, 0x74)
    _, tree = find_dtb(lzma.decompress(payload[off:off + size], format=lzma.FORMAT_ALONE))
    validate_tree(tree)
    require(len(payload) <= LOGICAL_SIZE, 'Oversized logical payload')
    result = bytearray(b'\xff' * FLASH_SIZE)
    result[:LOW_START] = a[:LOW_START]
    result[FACTORY_START:HIGH_START] = a[FACTORY_START:HIGH_START]
    low = payload[:LOW_SIZE]
    result[LOW_START:LOW_START + len(low)] = low
    if len(payload) > LOW_SIZE:
        result[HIGH_START:HIGH_START + len(payload) - LOW_SIZE] = payload[LOW_SIZE:]
    require(result[:LOW_START] == a[:LOW_START], 'Bootloader changed')
    require(result[FACTORY_START:HIGH_START] == a[FACTORY_START:HIGH_START], 'Factory data changed')
    logical = bytes(result[LOW_START:FACTORY_START] + result[HIGH_START:])
    require(logical[:len(payload)] == payload, 'Concat mapping failed')
    require(len(result) == FLASH_SIZE, 'Incorrect programmer image size')
    require(not output.exists(), 'Refusing to overwrite an existing image')
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(result)
    report = {'original_sha256': sha(a), 'payload_sha256': sha(payload), 'image_sha256': sha(result),
              'image_size': len(result), 'independent_reads_match': True, 'bootloader_unchanged': True,
              'factory_data_at_original_offsets_unchanged': True, 'hardware_tested': False,
              'programmer_only': True, 'contains_private_device_data': True}
    output.with_suffix('.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    output.with_suffix('.sha256').write_text(sha(result) + '  ' + output.name + '\n', encoding='ascii')
    print(json.dumps(report, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    p = commands.add_parser('prepare')
    p.add_argument('--source', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--lzma-tool', type=Path, required=True)
    p.add_argument('--version', choices=BASES, default='23.05.6')
    p = commands.add_parser('assemble')
    for flag in ['dump', 'read2', 'payload', 'output']:
        p.add_argument('--' + flag, type=Path, required=True)
    p = commands.add_parser('download')
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--version', choices=BASES, default='23.05.6')
    args = parser.parse_args()
    if args.command == 'prepare':
        prepare(args.source, args.out, args.lzma_tool, args.version)
    elif args.command == 'assemble':
        assemble(args.dump, args.read2, args.payload, args.output)
    else:
        data = urllib.request.urlopen(base_url(args.version), timeout=120).read()
        require(sha(data) == BASES[args.version], 'Official image checksum mismatch')
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(data)


if __name__ == '__main__':
    main()
