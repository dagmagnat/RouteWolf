#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Measured Omni II WAN-port correction and experimental 16 MiB preparation.

No flashing; private original boot/env/factory data never enters public builds.
"""
import argparse
import copy
import json
import lzma
import os
from pathlib import Path
import stat
import struct
import subprocess
import tempfile
import urllib.request
import zlib

from c20_isp_16m import Fdt, cells, require, sha

BASES = {
    '23.05.6': '97d949b1d76866de0aa36361cdcde00143b857bbb16aa50d74b07eca694e33bc',
    '24.10.8': '549c02c548187ad772a9a418014d21c8e492bc7e28c643a713982898b5d1fa2d',
    '25.12.0': 'cf5b45fdd1817dfba4a49d6ce6deedd6b022b7000f21be601ccd88b69569ae6b',
}
BOARD = b'zyxel,keenetic-omni-ii\0'
START = 0x50000
FIRSTBOOT = 'etc/uci-defaults/99-omni-ii-wan4'
MIGRATION = b'''#!/bin/sh
# Correct the measured Omni II physical WAN/LAN mapping, preserving custom VLANs.
[ "$(cat /tmp/sysinfo/board_name)" = 'zyxel,keenetic-omni-ii' ] || exit 0
. /lib/functions.sh
lan_section=
wan_section=
vlan_count=0
find_vlan() {
 local section="$1" device vlan ports
 config_get device "$section" device
 config_get vlan "$section" vlan
 config_get ports "$section" ports
 [ "$device" = switch0 ] || return 0
 vlan_count=$((vlan_count + 1))
 case "$vlan:$ports" in
  '1:1 2 3 4 6t') lan_section="$section" ;;
  '2:0 6t') wan_section="$section" ;;
 esac
}
config_load network
config_foreach find_vlan switch_vlan
if [ "$vlan_count" = 2 ] && [ -n "$lan_section" ] && [ -n "$wan_section" ]; then
 uci set "network.$lan_section.ports=0 1 2 3 6t"
 uci set "network.$wan_section.ports=4 6t"
 uci commit network
fi
# Enable the separate upgrade compatibility family only on the 16 MiB DTB layout.
for path in /sys/class/mtd/mtd*; do
 if [ "$(cat "$path/name" 2>/dev/null)" = firmware ] && [ "$(cat "$path/size" 2>/dev/null)" = 16449536 ]; then
  uci set 'system.@system[0].compat_version=2.0'
  uci commit system
 fi
done
exit 0
'''


def patch_defaults(data):
    """Split Omni II out of its shared case; don't change other router models."""
    marker = b'\tzyxel,keenetic-omni-ii)\n'
    require(data.count(marker) == 1, 'Expected exactly one shared Omni II case')
    lines = data.splitlines(keepends=True)
    pos = lines.index(marker)
    require(lines[pos-1].endswith(b'|\\\n'), 'Unexpected shared case structure')
    lines[pos-1] = lines[pos-1][:-3] + b')\n'
    del lines[pos]
    data = b''.join(lines)
    marker = b'\tcase $board in\n'
    require(data.count(marker) >= 1, 'Missing board dispatcher')
    case = (b'\tzyxel,keenetic-omni-ii)\n'
            b'\t\t# Physical blue Internet socket is switch port 4 on the tested board.\n'
            b'\t\tucidef_add_switch "switch0" \\\n'
            b'\t\t\t"0:lan" "1:lan" "2:lan" "3:lan" "4:wan" "6@eth0"\n'
            b'\t\t;;\n')
    return data.replace(marker, marker + case, 1)


def split_image(image):
    metadata = None
    while image[-16:-12] == b'FWx0':
        _, crc, kind, size = struct.unpack('>IIB3xI', image[-16:])
        require(16 <= size <= len(image), 'Invalid fwtool trailer')
        require(crc == zlib.crc32(image[:-16]) ^ 0xffffffff, 'Invalid fwtool CRC')
        if kind == 1:
            require(image[-size:-size+8] == b'\0'*8, 'Unknown metadata format')
            metadata = json.loads(image[-size+8:-16])
        image = image[:-size]
    require(metadata is not None, 'Missing fwtool metadata')
    return image, metadata


def metadata_image(payload, metadata):
    body = b'\0'*8 + (json.dumps(metadata, separators=(',', ':'))+'\n').encode()
    data = payload + body
    return data + struct.pack('>IIB3xI', 0x46577830, zlib.crc32(data)^0xffffffff, 1, len(body)+16)


def check_kernel(kernel):
    require(len(kernel) >= 64 and kernel[:4] == cells(0x27051956), 'Not a uImage')
    header = bytearray(kernel[:64]); stored = struct.unpack_from('>I', header, 4)[0]
    header[4:8] = b'\0'*4
    require(zlib.crc32(header) == stored, 'uImage header CRC mismatch')
    size = struct.unpack_from('>I', kernel, 12)[0]
    require(len(kernel) == size+64 and kernel[31] == 3, 'Unexpected LZMA uImage')
    require(zlib.crc32(kernel[64:]) == struct.unpack_from('>I', kernel, 24)[0], 'uImage data CRC mismatch')


def pad_payload(data):
    data = bytearray(data)
    mask = 65536
    while mask:
        align = mask & -mask
        end = (len(data)+align-1) & ~(align-1)
        data.extend(b'\xff'*(end-len(data)))
        for bit in (4096,65536):
            if end % bit == 0: mask &= ~bit
        data.extend(b'\xde\xad\xc0\xde')
    return bytes(data)


def find_tree(raw):
    found = []
    pos = 0
    while True:
        pos = raw.find(cells(0xd00dfeed), pos)
        if pos < 0: break
        size = struct.unpack_from('>I', raw, pos+4)[0]
        if size >= 40 and pos+size == len(raw):
            tree = Fdt(raw[pos:])
            if tree.root.props.get('compatible', b'').startswith(BOARD): found.append((pos,tree))
        pos += 4
    require(len(found) == 1, 'Expected one appended Omni II DTB')
    return found[0]


def kernel_for_capacity(kernel, encoder, mib):
    check_kernel(kernel)
    raw = lzma.decompress(kernel[64:], format=lzma.FORMAT_ALONE)
    pos, tree = find_tree(raw)
    before = copy.deepcopy(tree)
    ethernet = [n for n in tree.root.walk() if 'mediatek,portmap' in n.props]
    require(len(ethernet)==1 and ethernet[0].props['mediatek,portmap']==b'wllll\0', 'Unexpected initial switch mapping')
    # This driver mapping is active before userspace configures the switch.
    ethernet[0].props['mediatek,portmap']=b'llllw\0'
    firmware = next(n for n in tree.root.walk() if n.props.get('label') == b'firmware\0')
    require(firmware.props['reg'] == cells(START, 0x7b0000), 'Unexpected original flash layout')
    if mib==16:
        firmware.props['reg'] = cells(START, 0xfb0000)
        tree.root.props['model'] = b'Zyxel Keenetic Omni II 16M experimental\0'
        tree.root.props['openwrt,compat-version'] = b'2.0\0'
    require(next(n for n in before.root.walk() if n.props.get('label') == b'factory\0').props['reg'] == cells(0x40000,0x10000), 'Unexpected factory location')
    changed = raw[:pos]+tree.encode()
    with tempfile.TemporaryDirectory() as name:
        root = Path(name); plain=root/'raw'; encoded=root/'encoded'
        plain.write_bytes(changed)
        prop, dictionary = struct.unpack_from('<BI', kernel, 64)
        require(dictionary > 0 and not dictionary & (dictionary-1), 'Unknown LZMA dictionary')
        subprocess.run([str(encoder),'e',str(plain),str(encoded),f'-lc{prop%9}',f'-lp{prop//9%5}',f'-pb{prop//45}',f'-d{dictionary.bit_length()-1}'],check=True,capture_output=True)
        compressed=encoded.read_bytes()
    require(struct.unpack_from('<Q', compressed,5)[0] == len(changed), 'Expected known-size LZMA')
    require(lzma.decompress(compressed,format=lzma.FORMAT_ALONE)==changed,'LZMA roundtrip mismatch')
    header=bytearray(kernel[:64]);header[4:8]=b'\0'*4
    struct.pack_into('>I',header,12,len(compressed))
    struct.pack_into('>I',header,24,zlib.crc32(compressed))
    struct.pack_into('>I',header,4,zlib.crc32(header))
    result=bytes(header)+compressed
    check_kernel(result)
    return result


def snapshot(root):
    result={}
    for path in root.rglob('*'):
        info=path.lstat()
        if stat.S_ISLNK(info.st_mode): content=('link',os.readlink(path))
        elif stat.S_ISREG(info.st_mode): content=('file',sha(path.read_bytes()))
        elif stat.S_ISDIR(info.st_mode): content=('directory',)
        else: content=('special',info.st_rdev)
        result[path.relative_to(root).as_posix()]=(info.st_mode,info.st_uid,info.st_gid,content)
    return result


def rootfs_fix(rootfs):
    require(os.name=='posix' and os.geteuid()==0,'Rootfs rebuild requires Linux root')
    block, timestamp=struct.unpack_from('<I',rootfs,12)[0],struct.unpack_from('<I',rootfs,8)[0]
    require(struct.unpack_from('<H',rootfs,20)[0]==4,'Expected XZ SquashFS')
    with tempfile.TemporaryDirectory() as name:
        temp=Path(name);source=temp/'source';target=temp/'rebuilt';before=temp/'before';after=temp/'after'
        source.write_bytes(rootfs)
        subprocess.run(['unsquashfs','-no-progress','-d',str(before),str(source)],check=True,stdout=subprocess.DEVNULL)
        original=snapshot(before)
        board=before/'etc/board.d/02_network';board.write_bytes(patch_defaults(board.read_bytes()))
        script=before/FIRSTBOOT;require(not script.exists(),'Unexpected migration script')
        script.write_bytes(MIGRATION);script.chmod(0o755)
        subprocess.run(['sh','-n',str(board)],check=True)
        subprocess.run(['sh','-n',str(script)],check=True)
        subprocess.run(['mksquashfs',str(before),str(target),'-noappend','-no-progress','-nopad','-processors','1','-comp','xz','-b',str(block),'-mkfs-time',str(timestamp)],check=True,stdout=subprocess.DEVNULL)
        subprocess.run(['unsquashfs','-no-progress','-d',str(after),str(target)],check=True,stdout=subprocess.DEVNULL)
        rebuilt=snapshot(after)
        require(rebuilt.keys()-original.keys()=={FIRSTBOOT} and not original.keys()-rebuilt.keys(),'Unexpected files added/removed')
        require({n for n in original if original[n]!=rebuilt[n]}=={'etc/board.d/02_network'},'Unexpected rootfs changes')
        require((after/FIRSTBOOT).read_bytes()==MIGRATION,'Migration changed during compression')
        return target.read_bytes()


def prepare(source, version, out, encoder):
    original=source.read_bytes();require(sha(original)==BASES[version],'Not pinned official Omni II firmware')
    payload,metadata=split_image(original)
    require(metadata['version']['version']==version and 'zyxel,keenetic-omni-ii' in metadata['supported_devices'],'Wrong metadata')
    size=struct.unpack_from('>I',payload,12)[0]+64;kernel=payload[:size];check_kernel(kernel)
    require(payload[size:size+4]==b'hsqs','Missing SquashFS')
    used=struct.unpack_from('<Q',payload,size+40)[0];rootfs=payload[size:size+used]
    require(pad_payload(kernel+rootfs)==payload,'Packer does not reproduce original payload')
    changed=rootfs_fix(rootfs)
    out.mkdir(parents=True,exist_ok=True)
    reports={}
    for mib in (8,16):
        new_kernel=kernel_for_capacity(kernel,encoder,mib)
        firmware=pad_payload(new_kernel+changed)
        require(len(firmware)<mib*1048576-START,'Payload exceeds physical flash')
        meta=copy.deepcopy(metadata);meta['omni_ports']={'wan_switch_port':4,'early_kernel_switch_mapping':'llllw','lan_switch_ports':[0,1,2,3],'physical_flash_bytes':mib*1048576,'experimental_image':True,'live_config_fix_verified':True,'kernel_boot_fix_hardware_tested':False}
        if mib==16:
            meta['compat_version']='2.0'
            meta['compat_message']='Only for a physically converted and verified 16 MiB Omni II. First installation requires its private programmer image. Never force this onto an 8 MiB unit.'
            meta['new_supported_devices']=meta['supported_devices']
            meta['supported_devices']=['16MiB-ONLY-use-private-programmer-for-first-conversion']
        image=metadata_image(firmware,meta);require(split_image(image)[0]==firmware,'Metadata roundtrip failed')
        stem=f'openwrt-{version}-omni-ii-WAN4-{mib}MiB-UNTESTED'
        (out/(stem+'-sysupgrade.bin')).write_bytes(image)
        (out/(stem+'-payload.bin')).write_bytes(firmware)
        (out/(stem+'-metadata.json')).write_text(json.dumps(meta,separators=(',',':'))+'\n')
        (out/(stem+'-sysupgrade.bin.sha256')).write_text(sha(image)+'  '+stem+'-sysupgrade.bin\n')
        reports[str(mib)]={'sysupgrade_sha256':sha(image),'payload_sha256':sha(firmware),'size':len(image),'kernel_code_unchanged':True,'dtb_initial_switch_mapping':'llllw','rootfs_existing_files_changed':['etc/board.d/02_network'],'rootfs_added_files':[FIRSTBOOT],'repacked_firmware_hardware_tested':False,'replacement_flash_bootloader_tested':False}
    report={'version':version,'source_sha256':sha(original),'live_fix_verified_on':'Omni II running 25.12.0','outputs':reports,'private_boot_env_factory_included':False,'automatic_flashing':False}
    (out/'build-report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps(report,indent=2))


def assemble(read1,read2,payload,output):
    require(read1.resolve()!=read2.resolve(),'Need independent backup reads')
    a,b=read1.read_bytes(),read2.read_bytes()
    require(len(a)==len(b)==0x800000 and a[:START]==b[:START],'Original protected backup mismatch')
    require(len(set(a[0x40000:START]))>16 and b'U-Boot' in a[:0x30000],'Missing original boot/factory data')
    data=payload.read_bytes();size=struct.unpack_from('>I',data,12)[0]+64;check_kernel(data[:size])
    _,tree=find_tree(lzma.decompress(data[64:size],format=lzma.FORMAT_ALONE))
    require(next(n for n in tree.root.walk() if n.props.get('label')==b'firmware\0').props['reg']==cells(START,0xfb0000),'Not 16 MiB firmware')
    require(len(data)<0x1000000-START,'Oversize firmware')
    require(not output.exists() and output.resolve() not in (read1.resolve(),read2.resolve()),'Refusing overwrite')
    image=a[:START]+data+b'\xff'*(0x1000000-START-len(data));require(len(image)==0x1000000,'Wrong programmer size')
    output.parent.mkdir(parents=True,exist_ok=True);output.write_bytes(image)
    output.with_suffix('.sha256').write_text(sha(image)+'  '+output.name+'\n')
    output.with_suffix('.json').write_text(json.dumps({'image_sha256':sha(image),'protected_backup_sha256':sha(a[:START]),'private_device_data':True,'programmer_only':True,'hardware_tested':False},indent=2)+'\n')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);commands=parser.add_subparsers(dest='command',required=True)
    p=commands.add_parser('download');p.add_argument('--version',choices=BASES,required=True);p.add_argument('--output',type=Path,required=True)
    p=commands.add_parser('prepare');p.add_argument('--source',type=Path,required=True);p.add_argument('--version',choices=BASES,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--encoder',type=Path,required=True)
    p=commands.add_parser('assemble');p.add_argument('--read1',type=Path,required=True);p.add_argument('--read2',type=Path,required=True);p.add_argument('--payload',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    if args.command=='download':
        url=f'https://archive.openwrt.org/releases/{args.version}/targets/ramips/mt7620/openwrt-{args.version}-ramips-mt7620-zyxel_keenetic-omni-ii-squashfs-sysupgrade.bin'
        data=urllib.request.urlopen(url,timeout=60).read();require(sha(data)==BASES[args.version],'Download SHA256 mismatch');args.output.write_bytes(data)
    elif args.command=='prepare':prepare(args.source,args.version,args.out,args.encoder)
    else:assemble(args.read1,args.read2,args.payload,args.output)
