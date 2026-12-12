"""Validate the model, boot image and the root filesystem before delivery."""
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def read_squashfs(image, name):
    return subprocess.check_output(['unsquashfs', '-cat', str(image), name]).decode()


def read_package_status(status):
    packages = {}
    for paragraph in status.split('\n\n'):
        fields = dict(line.split(': ', 1) for line in paragraph.splitlines() if ': ' in line)
        if 'Package' in fields:
            packages[fields['Package']] = fields
    return packages


def main(target, output):
    (image,) = target.glob('*xiaomi_miwifi-r3-squashfs-sysupgrade.bin')
    (manifest,) = target.glob('*.manifest')
    metadata = json.loads(subprocess.check_output(['staging_dir/host/bin/fwtool', '-q', '-i', '-', str(image)]))
    require(metadata['supported_devices'] == ['xiaomi,miwifi-r3'], 'Unexpected supported model')
    require(metadata['version']['version'] == '23.05.6', 'Unexpected firmware version')
    require(metadata['version']['target'] == 'ramips/mt7620', 'Unexpected OpenWrt target')
    with tarfile.open(image) as archive:
        board = 'sysupgrade-xiaomi_miwifi-r3/'
        require(archive.extractfile(board + 'CONTROL').read().strip() == b'BOARD=xiaomi_miwifi-r3', 'Wrong sysupgrade board')
        kernel = archive.extractfile(board + 'kernel').read()
        rootfs = archive.extractfile(board + 'root').read()
    require(len(kernel) <= 4 * 1024**2, 'Kernel exceeds the 4 MiB NAND slot')
    require(len(rootfs) <= 32 * 1024**2 and rootfs[:4] == b'hsqs', 'Invalid squashfs root')
    magic, header_crc, _, size, _, _, data_crc = struct.unpack_from('>7I', kernel)
    require(magic == 0x27051956 and kernel[29] == 5, 'Invalid MIPS U-Boot image')
    require(zlib.crc32(kernel[:4] + bytes(4) + kernel[8:64]) == header_crc, 'Invalid kernel header checksum')
    require(size == len(kernel) - 64 and zlib.crc32(kernel[64:]) == data_crc, 'Invalid kernel data checksum')
    with tempfile.TemporaryDirectory() as work:
        filesystem = Path(work) / 'root.squashfs'
        filesystem.write_bytes(rootfs)
        packages = read_package_status(read_squashfs(filesystem, 'usr/lib/opkg/status'))
        release = read_squashfs(filesystem, 'etc/openwrt_release')
        require("DISTRIB_RELEASE='23.05.6'" in release, 'Unexpected root filesystem version')
        menu = read_squashfs(filesystem, 'usr/share/luci/menu.d/luci-app-opkg.json')
        require('admin/system/opkg' in json.loads(menu), 'Missing the LuCI Software menu')
        ui_proto = read_squashfs(filesystem, 'www/luci-static/resources/protocol/amneziawg.js')
        for field in ("registerProtocol('amneziawg'", '_import', 'awg_header_protection_key', 'awg_content_padding_addition'):
            require(field in ui_proto, 'Missing the AWG LuCI feature ' + field)
        read_squashfs(filesystem, 'www/luci-static/resources/view/amneziawg/status.js')
        read_squashfs(filesystem, 'usr/share/rpcd/ucode/luci.amneziawg')
        json.loads(read_squashfs(filesystem, 'usr/share/rpcd/acl.d/luci-amneziawg.json'))
        xray = Path(work) / 'xray'
        with xray.open('wb') as binary:
            subprocess.run(['unsquashfs', '-cat', str(filesystem), 'usr/bin/xray'], stdout=binary, check=True)
        xray.chmod(0o755)
        test_config = Path(__file__).with_name('verify-xray.json')
        result = subprocess.check_output(['qemu-mipsel', '-cpu', '24Kc', str(xray), 'run', '-test', '-c', str(test_config)], text=True)
        require('Configuration OK' in result, 'The bundled Xray did not validate the VLESS/TUN configuration')
        proto = read_squashfs(filesystem, 'lib/netifd/proto/amneziawg.sh')
        require('awg_random_trailers' in proto, 'Missing AWG 3.1 protocol options')
    wanted = ['kernel', 'opkg', 'luci-ssl', 'dnsmasq-full', 'kmod-rt2800-soc',
              'kmod-mt76x2', 'luci-app-opkg', 'kmod-amneziawg', 'amneziawg-tools', 'kmod-nf-conntrack-netlink']
    wanted += ['luci-proto-amneziawg', 'luci-i18n-amneziawg-ru', 'kmod-tun', 'curl', 'xray-core']
    for name in wanted:
        require(name in packages, 'Missing package ' + name)
    abi = packages['kernel']['Version']
    require(abi.startswith('5.15.189-'), 'Unexpected kernel version')
    require(abi in packages['kmod-amneziawg']['Depends'], 'AWG module requires a different kernel ABI')
    require(packages['amneziawg-tools']['Version'].startswith('3.1.'), 'Unexpected AWG tools version')
    require(packages['luci-proto-amneziawg']['Version'].startswith('3.1.'), 'Unexpected AWG LuCI version')
    require(abi in packages['kmod-tun']['Depends'], 'TUN module requires a different kernel ABI')
    for product in (image, manifest):
        shutil.copy2(product, output)
    for recovery in target.glob('*xiaomi_miwifi-r3-initramfs-kernel.bin'):
        shutil.copy2(recovery, output)
    report = {'metadata': metadata, 'kernel_bytes': len(kernel), 'squashfs_bytes': len(rootfs),
              'packages': {name: packages[name]['Version'] for name in wanted}}
    (output / 'verification.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main(Path(sys.argv[1]), Path(sys.argv[2]))
