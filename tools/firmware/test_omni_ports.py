"""Check official data preservation and the measured Omni II port correction."""
import copy
import json
import lzma
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import omni_ports as fw


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.version=os.environ['OMNI_VERSION']
        cls.source=Path(os.environ['OMNI_SOURCE']).read_bytes()
        cls.out=Path(os.environ['OMNI_OUTPUT'])
        cls.payload,cls.meta=fw.split_image(cls.source)
        cls.size=64+struct.unpack_from('>I',cls.payload,12)[0]
        cls.raw=lzma.decompress(cls.payload[64:cls.size],format=lzma.FORMAT_ALONE)
        cls.pos,cls.tree=fw.find_tree(cls.raw)

    def test_packer_reproduces_official_source(self):
        used=struct.unpack_from('<Q',self.payload,self.size+40)[0]
        self.assertEqual(fw.pad_payload(self.payload[:self.size+used]),self.payload)

    def test_kernel_and_every_original_dtb_property_preserved(self):
        def flat(tree):
            result={}
            def walk(node,path):
                path+='/'+node.name;result[path]=node.props
                for child in node.children:walk(child,path)
            walk(tree.root,'');return result
        for size in (8,16):
            b=next(self.out.glob(f'*-{size}MiB-UNTESTED-payload.bin')).read_bytes()
            end=64+struct.unpack_from('>I',b,12)[0];fw.check_kernel(b[:end])
            raw=lzma.decompress(b[64:end],format=lzma.FORMAT_ALONE);pos,tree=fw.find_tree(raw)
            self.assertEqual(raw[:pos],self.raw[:self.pos])
            expected=copy.deepcopy(self.tree)
            next(n for n in expected.root.walk() if 'mediatek,portmap' in n.props).props['mediatek,portmap']=b'llllw\0'
            if size==16:
                expected.root.props['model']=b'Zyxel Keenetic Omni II 16M experimental\0'
                expected.root.props['openwrt,compat-version']=b'2.0\0'
                next(n for n in expected.root.walk() if n.props.get('label')==b'firmware\0').props['reg']=fw.cells(0x50000,0xfb0000)
            self.assertEqual(flat(tree),flat(expected))

    def test_rootfs_and_default_switch_roles(self):
        for capacity in (8,16):
            image=next(self.out.glob(f'*-{capacity}MiB-UNTESTED-sysupgrade.bin')).read_bytes()
            payload,meta=fw.split_image(image)
            self.assertEqual(meta['omni_ports']['wan_switch_port'],4)
            self.assertEqual(meta['omni_ports']['physical_flash_bytes'],capacity*1048576)
            self.assertEqual(image[-8],1)
            if capacity==16:
                self.assertEqual(meta['compat_version'],'2.0')
                self.assertNotIn('zyxel,keenetic-omni-ii',meta['supported_devices'])
                self.assertIn('zyxel,keenetic-omni-ii',meta['new_supported_devices'])
            off=64+struct.unpack_from('>I',payload,12)[0];used=struct.unpack_from('<Q',payload,off+40)[0]
            with tempfile.TemporaryDirectory() as name:
                temp=Path(name);src=temp/'fs';root=temp/'root';src.write_bytes(payload[off:off+used])
                subprocess.run(['unsquashfs','-no-progress','-d',str(root),str(src)],check=True,stdout=subprocess.DEVNULL)
                board=(root/'etc/board.d/02_network').read_text()
                function=board[board.index('ramips_setup_interfaces()'):board.index('ramips_setup_macs()')]
                for model,expected in [('zyxel,keenetic-omni-ii','0:lan 1:lan 2:lan 3:lan 4:wan'),('asus,rt-ac51u','1:lan 2:lan 3:lan 4:lan 0:wan')]:
                    result=subprocess.check_output(['sh','-c','ucidef_add_switch() { echo "$*"; };\n'+function+'\nramips_setup_interfaces "$1"','check',model],text=True)
                    self.assertIn(expected,result)
                self.assertEqual((root/fw.FIRSTBOOT).read_bytes(),fw.MIGRATION)

    def test_private_assembly_rejects_bad_backup(self):
        with tempfile.TemporaryDirectory() as name:
            root=Path(name);a=root/'one';b=root/'two';p=root/'payload';out=root/'out'
            raw=bytearray(b'\xff'*0x800000);raw[:6]=b'U-Boot';raw[0x40000:0x50000]=bytes(i%251 for i in range(65536))
            a.write_bytes(raw);b.write_bytes(raw);p.write_bytes(next(self.out.glob('*16MiB-UNTESTED-payload.bin')).read_bytes())
            fw.assemble(a,b,p,out);image=out.read_bytes()
            self.assertEqual(len(image),0x1000000);self.assertEqual(image[:0x50000],raw[:0x50000])
            raw[0x40004]^=1;b.write_bytes(raw)
            with self.assertRaisesRegex(ValueError,'backup mismatch'):fw.assemble(a,b,p,root/'bad')


if __name__=='__main__':unittest.main()
