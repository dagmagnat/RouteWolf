#!/usr/bin/env python3
"""Integration checks against the pinned official image; synthetic owner data only."""
import copy
import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
import lzma

import c20_isp_16m as fw


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.source = Path(os.environ['C20_BASE_IMAGE'])
        cls.out = cls.root / 'prepared'
        cls.version = os.environ.get('C20_VERSION', '23.05.6')
        cls.customize_web = os.environ.get('C20_CUSTOMIZE_WEB', '1') != '0'
        fw.prepare(cls.source, cls.out, Path(os.environ['C20_LZMA_TOOL']), cls.version,
                   customize_web=cls.customize_web)
        cls.payload_path = cls.out / 'firmware-16m-payload.bin'
        cls.payload = cls.payload_path.read_bytes()
        cls.original = fw.strip_trailers(cls.source.read_bytes())
        off, size = struct.unpack_from('>II', cls.original, 0x74)
        cls.original_raw = lzma.decompress(cls.original[off:off + size], format=lzma.FORMAT_ALONE)
        _, cls.old_tree = fw.find_dtb(cls.original_raw)
        cls.tree = fw.Fdt((cls.out / 'device-16m.dtb').read_bytes())
        fake = bytearray(b'\xff' * 0x800000)
        fake[0:12] = b'U-Boot 1.1.3'
        fake[128:137] = b'W25Q128BV'
        fake[0x7df100:0x7df106] = bytes.fromhex('020000000001')
        fake[0x7f0000:0x7f0002] = b'\x28\x76'
        fake[0x7f8000:0x7f8002] = b'\x10\x76'
        # Patterns across the protected area make any accidental write detectable.
        for i in range(0x7c0000, 0x7d0000):
            fake[i] = i % 251
        cls.dump1, cls.dump2 = cls.root / 'read1.bin', cls.root / 'read2.bin'
        cls.dump1.write_bytes(fake)
        cls.dump2.write_bytes(fake)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_gpio_network_and_factory_description_unchanged(self):
        def flatten(tree):
            result = {}
            def walk(node, path):
                path += '/' + node.name
                result[path] = node.props
                for child in node.children:
                    walk(child, path)
            walk(tree.root, '')
            return result
        before, after = flatten(self.old_tree), flatten(self.tree)
        for path, props in before.items():
            if path == '/':
                self.assertEqual({k: v for k, v in props.items() if k != 'model'},
                                 {k: v for k, v in after[path].items() if k != 'model'})
            elif not path.endswith('/partitions/partition@20000'):
                self.assertEqual(props, after[path], path)
        fw.validate_tree(self.tree)

    def test_kernel_code_source_rootfs_and_final_payload_integrity(self):
        raw = lzma.decompress((self.out / 'kernel-16m.lzma').read_bytes(), format=lzma.FORMAT_ALONE)
        offset, _ = fw.find_dtb(self.original_raw)
        self.assertEqual(raw[:offset], self.original_raw[:offset])
        roff, rsize = struct.unpack_from('>II', self.original, 0x7c)
        self.assertEqual((self.out / 'rootfs-official.squashfs').read_bytes(), self.original[roff:roff + rsize])
        fw.check_md5(self.payload)
        report = json.loads((self.out / 'build-report.json').read_text())
        self.assertEqual(report['rootfs_unchanged'], not (self.version == '24.10.8' and self.customize_web))
        roff, rsize = struct.unpack_from('>II', self.payload, 0x7c)
        self.assertEqual(self.payload[roff:roff+rsize], (self.out / 'rootfs-16m.squashfs').read_bytes())

    def test_programmer_image_keeps_boot_and_factory_at_original_offsets(self):
        target = self.root / 'device-test-only.bin'
        fw.assemble(self.dump1, self.dump2, self.payload_path, target)
        image, original = target.read_bytes(), self.dump1.read_bytes()
        self.assertEqual(len(image), 0x1000000)
        self.assertEqual(image[:0x20000], original[:0x20000])
        self.assertEqual(image[0x7c0000:0x800000], original[0x7c0000:0x800000])
        self.assertEqual(image[0x800000:], b'\xff' * 0x800000)
        self.assertFalse(json.loads(target.with_suffix('.json').read_text())['hardware_tested'])

    def test_data_crosses_concat_boundary_without_touching_factory(self):
        expanded = bytearray(self.payload + b'\xff' * (fw.LOW_SIZE + 4096 - len(self.payload)))
        expanded[-16:] = bytes(range(16))
        expanded[0x40:0x50] = fw.SALT
        import hashlib
        expanded[0x40:0x50] = hashlib.md5(expanded).digest()
        p = self.root / 'expanded.bin'
        p.write_bytes(expanded)
        target = self.root / 'concat-test-only.bin'
        fw.assemble(self.dump1, self.dump2, p, target)
        image = target.read_bytes()
        self.assertEqual(image[0x7c0000:0x800000], self.dump1.read_bytes()[0x7c0000:0x800000])
        self.assertEqual(image[0x800000:0x801000], expanded[fw.LOW_SIZE:])

    def test_mismatch_and_original_overwrite_are_rejected(self):
        bad = self.root / 'bad-read.bin'
        b = bytearray(self.dump2.read_bytes())
        b[12345] ^= 1
        bad.write_bytes(b)
        with self.assertRaisesRegex(ValueError, 'identical'):
            fw.assemble(self.dump1, bad, self.payload_path, self.root / 'bad.bin')
        with self.assertRaisesRegex(ValueError, 'overwrite'):
            fw.assemble(self.dump1, self.dump2, self.payload_path, self.dump1)
        with self.assertRaisesRegex(ValueError, 'separate'):
            fw.assemble(self.dump1, self.dump1, self.payload_path, self.root / 'same.bin')

    def test_upgrade_metadata_crc_and_source_version(self):
        name = f'openwrt-{self.version}-archer-c20-isp-v5-16m-EXPERIMENTAL-sysupgrade.bin'
        upgrade = (self.out / name).read_bytes()
        self.assertEqual(fw.strip_trailers(upgrade), self.payload)
        meta = fw.extract_metadata(upgrade)
        self.assertEqual(meta['version']['version'], self.version)
        self.assertEqual(meta['c20_isp_16m']['physical_flash_size'], 0x1000000)
        self.assertEqual(meta['c20_isp_16m']['source_sha256'], fw.BASES[self.version])
        self.assertEqual(meta['supported_devices'], fw.extract_metadata(self.source.read_bytes())['supported_devices'])
        altered = bytearray(upgrade)
        altered[512] ^= 1
        with self.assertRaisesRegex(ValueError, 'CRC mismatch'):
            fw.strip_trailers(altered)
        # Never retain the official signature, which cannot sign a modified image.
        self.assertEqual(upgrade[-8], 1)

    def test_wrong_device_or_source_is_rejected(self):
        altered = self.root / 'wrong.bin'
        altered.write_bytes(self.source.read_bytes()[:-1] + b'x')
        with self.assertRaisesRegex(ValueError, 'pinned'):
            fw.prepare(altered, self.root / 'wrong-out', Path(os.environ['C20_LZMA_TOOL']), self.version)
        tree = copy.deepcopy(self.tree)
        next(n for n in tree.root.walk() if n.props.get('label') == b'factory\0').props['reg'] = fw.cells(0xfd0000, 0x30000)
        with self.assertRaises(ValueError):
            fw.validate_tree(tree)


if __name__ == '__main__':
    unittest.main()
