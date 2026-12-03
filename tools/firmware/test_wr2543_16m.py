"""Preservation and image integrity tests; synthetic device data only."""
import copy
import hashlib
import lzma
import os
from pathlib import Path
import struct
import tempfile
import unittest
import wr2543_16m as fw


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.version = os.environ['WR2543_VERSION']
        cls.source = Path(os.environ['WR2543_IMAGE'])
        cls.encoder = Path(os.environ['WR2543_ENCODER'])
        cls.out = cls.root/'output'
        fw.prepare(cls.source, cls.out, cls.encoder, cls.version)
        cls.original, _ = fw.strip_trailers(cls.source.read_bytes())
        cls.payload_path = cls.out/'firmware-16m-payload.bin'
        cls.payload = cls.payload_path.read_bytes()
        off, size = struct.unpack_from('>II', cls.original, 0x80)
        cls.raw = lzma.decompress(cls.original[off:off+size], format=lzma.FORMAT_ALONE)
        cls.pos, cls.tree = fw.find_dtb(cls.raw)
        cls.changed = fw.Fdt((cls.out/'device-16m.dtb').read_bytes())
        fake = bytearray(b'\xff'*0x800000)
        fake[:6] = b'U-Boot'
        fake[0x1fc00:0x1fc06] = b'\x02\x00\x00\x00\x00\x01'
        struct.pack_into('>I', fake, 0x20000+0x40, 0x25430001)
        fake[0x7f0000:] = bytes(i%251 for i in range(65536))
        cls.a, cls.b = cls.root/'read1.bin', cls.root/'read2.bin'
        cls.a.write_bytes(fake)
        # A live overlay is allowed to change; the original firmware is discarded.
        fake[0x7b5d83] ^= 1
        cls.b.write_bytes(fake)

    @classmethod
    def tearDownClass(cls): cls.temp.cleanup()

    def test_only_model_and_firmware_layout_change(self):
        def flatten(tree):
            data = {}
            def walk(node, path):
                path += '/'+node.name
                data[path] = node.props
                for child in node.children: walk(child, path)
            walk(tree.root, '')
            return data
        before, after = flatten(self.tree), flatten(self.changed)
        for path, props in before.items():
            if path == '/':
                self.assertEqual({k:v for k,v in props.items() if k!='model'},
                                 {k:v for k,v in after[path].items() if k!='model'})
            elif not path.endswith('/partitions/partition@20000'):
                self.assertEqual(props, after[path], path)
        fw.validate_tree(self.changed)

    def test_kernel_code_rootfs_and_metadata(self):
        raw = lzma.decompress((self.out/'kernel-16m.lzma').read_bytes(), format=lzma.FORMAT_ALONE)
        self.assertEqual(raw[:self.pos], self.raw[:self.pos])
        roff, size = struct.unpack_from('>II', self.original, 0x88)
        self.assertEqual((self.out/'rootfs-official.squashfs').read_bytes(), self.original[roff:roff+size])
        upgrade = next(self.out.glob('*sysupgrade.bin')).read_bytes()
        payload, meta = fw.strip_trailers(upgrade)
        self.assertEqual(payload, self.payload)
        self.assertEqual(meta['version']['version'], self.version)
        self.assertEqual(meta['wr2543_16m']['art_original_offset'], 0x7f0000)
        self.assertEqual(upgrade[-8], 1)

    def test_private_programmer_image_preserves_original_data(self):
        output = self.root/'programmer.bin'
        fw.assemble(self.a, self.b, self.payload_path, output)
        image, old = output.read_bytes(), self.a.read_bytes()
        self.assertEqual(len(image), 0x1000000)
        self.assertEqual(image[:0x20000], old[:0x20000])
        self.assertEqual(image[0x7f0000:0x800000], old[0x7f0000:])
        self.assertEqual(image[0x20000:0x20000+len(self.payload)], self.payload)

    def test_concat_boundary_skips_art(self):
        payload = bytearray(self.payload + b'\xff'*(fw.LOW_SIZE+4096-len(self.payload)))
        payload[-16:] = bytes(range(16))
        payload[0x4c:0x5c] = fw.SALT
        payload[0x4c:0x5c] = hashlib.md5(payload).digest()
        p = self.root/'expanded.bin';p.write_bytes(payload)
        target = self.root/'expanded-programmer.bin'
        fw.assemble(self.a, self.b, p, target)
        result = target.read_bytes()
        self.assertEqual(result[0x7f0000:0x800000], self.a.read_bytes()[0x7f0000:])
        self.assertEqual(result[0x800000:0x801000], payload[fw.LOW_SIZE:])

    def test_protected_mismatch_wrong_source_and_overwrite_rejected(self):
        bad = self.root/'bad-read.bin';data = bytearray(self.b.read_bytes());data[0x7f1000]^=1;bad.write_bytes(data)
        with self.assertRaisesRegex(ValueError, 'Protected reads differ'):
            fw.assemble(self.a, bad, self.payload_path, self.root/'bad.bin')
        with self.assertRaisesRegex(ValueError, 'overwrite'):
            fw.assemble(self.a, self.b, self.payload_path, self.a)
        wrong = self.root/'wrong-source.bin';wrong.write_bytes(b'wrong image')
        with self.assertRaisesRegex(ValueError, 'pinned'):
            fw.prepare(wrong, self.root/'bad-output', self.encoder, self.version)


if __name__ == '__main__': unittest.main()
