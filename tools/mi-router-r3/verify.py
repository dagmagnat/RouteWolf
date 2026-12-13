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


def main(target, output, version, kernel_release, image_only=False):
    (image,) = target.glob('*xiaomi_miwifi-r3-squashfs-sysupgrade.bin')
    (manifest,) = target.glob('*.manifest')
    metadata = json.loads(subprocess.check_output(['staging_dir/host/bin/fwtool', '-q', '-i', '-', str(image)]))
    supported = {'xiaomi,miwifi-r3'}
    if version in ('24.10.8', '25.12.6'):
        supported.add('miwifi-r3')
    require(set(metadata['supported_devices']) == supported, 'Unexpected supported model')
    require(metadata['compat_version'] == '1.0', 'Unexpected sysupgrade compatibility version')
    require(metadata['version']['version'] == version, 'Unexpected firmware version')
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
        if version == '25.12.6':
            packages = {}
            for line in manifest.read_text().splitlines():
                name, package_version = line.split(' - ', 1)
                packages[name] = {'Version': package_version}
            # Verify the actual filesystem provides apk and the MIPS kernel modules.
            entries = subprocess.check_output(['unsquashfs', '-ls', str(filesystem)], text=True).splitlines()
            for item in ('usr/bin/apk', f'lib/modules/{kernel_release}/tun.ko',
                         f'lib/modules/{kernel_release}/amneziawg.ko'):
                require('squashfs-root/' + item in entries, 'Missing APK image file ' + item)
            for module in ('tun', 'amneziawg', 'udp_tunnel', 'ip6_udp_tunnel'):
                module_path = f'lib/modules/{kernel_release}/{module}.ko'
                blob = subprocess.check_output(['unsquashfs', '-cat', str(filesystem), module_path])
                require(blob.startswith(b'\x7fELF') and blob[5] == 1 and int.from_bytes(blob[18:20], 'little') == 8,
                        'Unexpected module architecture for ' + module)
                require(f'vermagic={kernel_release} '.encode() in blob, 'Unexpected kernel version for ' + module)
        else:
            packages = read_package_status(read_squashfs(filesystem, 'usr/lib/opkg/status'))
        release = read_squashfs(filesystem, 'etc/openwrt_release')
        require(f"DISTRIB_RELEASE='{version}'" in release, 'Unexpected root filesystem version')
        ui_proto = read_squashfs(filesystem, 'www/luci-static/resources/protocol/amneziawg.js')
        for field in ("registerProtocol('amneziawg'", '_import', 'awg_header_protection_key', 'awg_content_padding_addition'):
            require(field in ui_proto, 'Missing the AWG LuCI feature ' + field)
        read_squashfs(filesystem, 'www/luci-static/resources/view/amneziawg/status.js')
        read_squashfs(filesystem, 'usr/share/rpcd/ucode/luci.amneziawg')
        json.loads(read_squashfs(filesystem, 'usr/share/rpcd/acl.d/luci-amneziawg.json'))
        if version != '23.05.6':
            tproxy = subprocess.check_output(['unsquashfs', '-cat', str(filesystem),
                                              f'lib/modules/{kernel_release}/nft_tproxy.ko'])
            require(f'vermagic={kernel_release} '.encode() in tproxy, 'TPROXY kernel mismatch')
            sysroot = Path(work) / 'sysroot'
            subprocess.run(['unsquashfs', '-no-progress', '-d', str(sysroot), str(filesystem),
                            'lib', 'usr/lib', 'usr/bin/sing-box'], check=True)
            sb = sysroot / 'usr/bin/sing-box'
            emu = ['qemu-mipsel', '-cpu', '24Kc', '-L', str(sysroot), str(sb)]
            info = subprocess.check_output(emu + ['version'], text=True, timeout=60)
            print(info)
            require(tuple(map(int, info.split()[2].split('.'))) >= (1, 12, 4), 'Old sing-box')
            for tag in ('with_quic', 'with_utls', 'with_clash_api'):
                require(tag in info, 'Missing sing-box feature ' + tag)
            cfg = Path(work) / 'tproxy.json'
            cfg.write_text(json.dumps({'inbounds': [{'type': 'tproxy', 'listen': '127.0.0.1',
                                                      'listen_port': 1602}], 'outbounds': [{'type': 'direct'}]}))
            subprocess.run(emu + ['check', '-c', str(cfg)], check=True, timeout=60)
        xray = Path(work) / 'xray'
        with xray.open('wb') as binary:
            subprocess.run(['unsquashfs', '-cat', str(filesystem), 'usr/bin/xray'], stdout=binary, check=True)
        xray.chmod(0o755)
        test_config = Path(__file__).with_name('verify-xray.json')
        result = subprocess.run(
            ['qemu-mipsel', '-cpu', '24Kc', str(xray), 'run', '-test', '-c', str(test_config)],
            capture_output=True, text=True, timeout=30
        )
        require(result.returncode == 0 and 'Configuration OK' in result.stdout, result.stdout + result.stderr)
        proto = read_squashfs(filesystem, 'lib/netifd/proto/amneziawg.sh')
        require('awg_random_trailers' in proto, 'Missing AWG 3.1 protocol options')
        package_manager = 'opkg' if version == '23.05.6' else 'package-manager'
        menu = read_squashfs(filesystem, f'usr/share/luci/menu.d/luci-app-{package_manager}.json')
        require(f'admin/system/{package_manager}' in json.loads(menu), 'Missing the LuCI Software menu')
    wanted = ['kernel', 'apk-mbedtls' if version == '25.12.6' else 'opkg', 'luci-ssl', 'dnsmasq-full', 'kmod-rt2800-soc',
              'kmod-mt76x2', 'kmod-amneziawg', 'amneziawg-tools', 'kmod-nf-conntrack-netlink',
              'luci-app-' + package_manager]
    wanted += ['luci-proto-amneziawg', 'luci-i18n-amneziawg-ru', 'kmod-tun', 'curl', 'xray-core']
    if version == '25.12.6':
        wanted += ['kmod-udptunnel4', 'kmod-udptunnel6']
    if version != '23.05.6':
        wanted += 'sing-box jq kmod-nft-tproxy coreutils-base64 bind-dig kmod-nf-tproxy kmod-inet-diag'.split()
    for name in wanted:
        require(name in packages, 'Missing package ' + name)
    abi = packages['kernel']['Version']
    abi_separator = '-' if version == '23.05.6' else '~'
    require(abi.startswith(kernel_release + abi_separator), 'Unexpected kernel version')
    if version == '25.12.6':
        if not image_only:
            for name in ('kmod-amneziawg', 'kmod-tun'):
                (apk,) = target.rglob(f'{name}-*.apk')
                metadata_dump = subprocess.check_output(['staging_dir/host/bin/apk', 'adbdump', str(apk)], text=True)
                require('kernel=' + abi in metadata_dump, name + ' requires a different kernel ABI')
    else:
        require(abi in packages['kmod-amneziawg']['Depends'], 'AWG module requires a different kernel ABI')
        require(abi in packages['kmod-tun']['Depends'], 'TUN module requires a different kernel ABI')
    require(packages['amneziawg-tools']['Version'].startswith('3.1.'), 'Unexpected AWG tools version')
    require(packages['luci-proto-amneziawg']['Version'].startswith('3.1.'), 'Unexpected AWG LuCI version')
    for product in (image, manifest):
        shutil.copy2(product, output)
    for recovery in target.glob('*xiaomi_miwifi-r3-initramfs-kernel.bin'):
        shutil.copy2(recovery, output)
    report = {'metadata': metadata, 'kernel_bytes': len(kernel), 'squashfs_bytes': len(rootfs),
              'packages': {name: packages[name]['Version'] for name in wanted}}
    (output / 'verification.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5:] == ['--image-only'])
