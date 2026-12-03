"""Exercise the shipped Windows CLI, native codec and paths containing Cyrillic."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class ConverterTests(unittest.TestCase):
    def test_native_conversion_and_rejection_without_overwrite(self):
        bundle = Path(os.environ['C20_WINDOWS_BUNDLE'])
        with tempfile.TemporaryDirectory(prefix='c20-конвертер-') as name:
            root = Path(name)
            env = dict(os.environ, TMP=str(root), TEMP=str(root), TMPDIR=str(root))
            for version in ('23.05.6', '24.10.8'):
                original = Path(os.environ['C20_OFFICIAL_' + version.replace('.', '_')])
                source = root / ('прошивка-' + version + '.bin')
                shutil.copy2(original, source)
                digest = hashlib.sha256(source.read_bytes()).hexdigest()
                output = root / ('результат-' + version)
                argv = [sys.executable, str(bundle / 'convert_openwrt.py'), str(source), '--output', str(output)]
                result = subprocess.run(argv, capture_output=True, text=True, encoding='utf-8', timeout=150, env=env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                report = json.loads((output / 'conversion-report.json').read_text(encoding='utf-8'))
                self.assertTrue(report['original_file_unchanged'])
                self.assertTrue(report['rootfs_unchanged'])
                self.assertFalse(report['automatic_flashing'])
                self.assertEqual(hashlib.sha256(source.read_bytes()).hexdigest(), digest)
                # The native C encoder must match the separately built upstream
                # Linux C++ encoder, not just decompress its own output.
                linux = Path(os.environ['C20_LINUX_' + version.replace('.', '_')])
                self.assertEqual((output / 'kernel-16m.lzma').read_bytes(), (linux / 'kernel-16m.lzma').read_bytes())
                image = output / report['sysupgrade_file']
                before = image.read_bytes()
                again = subprocess.run(argv, capture_output=True, timeout=20)
                self.assertNotEqual(again.returncode, 0)
                self.assertEqual(image.read_bytes(), before)
            wrong = root / 'неверный.bin'
            wrong.write_bytes(b'Not a supported firmware')
            target = root / 'не-должен-появиться'
            bad = subprocess.run([sys.executable, str(bundle / 'convert_openwrt.py'), str(wrong),
                                  '--output', str(target)], capture_output=True, timeout=20)
            self.assertNotEqual(bad.returncode, 0)
            self.assertFalse(target.exists())


if __name__ == '__main__':
    unittest.main()
