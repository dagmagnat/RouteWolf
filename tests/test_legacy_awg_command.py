"""Exercise the old package command name without touching the host filesystem."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'routewolf-install.sh').read_text(encoding='utf-8')
START = SOURCE.index('awg_ensure_legacy_command() {')
FUNCTION = SOURCE[START:SOURCE.index('\n}\n', START) + 3]


@unittest.skipIf(os.name == 'nt', 'Requires POSIX executable bits and native symlinks; covered in Linux CI')
class LegacyAwgCommandTests(unittest.TestCase):
    def run_fixture(self, *, owned=True, handler=True, existing=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / 'amneziawg'
            binary.write_text('#!/bin/sh\necho legacy-awg\n', encoding='utf-8')
            binary.chmod(0o755)
            protocol = root / 'protocol'
            protocol.write_text('WG=' + str(binary) + '\n' if handler else 'WG=/other/tool\n', encoding='utf-8')
            alias = root / 'awg'
            if existing:
                alias.write_text('keep-user-file', encoding='utf-8')
            function = FUNCTION.replace('/lib/netifd/proto/amneziawg.sh', str(protocol))
            function = function.replace('/usr/bin/amneziawg', str(binary)).replace('/usr/bin/awg', str(alias))
            function = function.replace('/etc/routewolf', str(root / 'state'))
            script = '''command() { return 1; }
pkg_is_installed() { return 0; }
opkg() { printf '%s\\n' "$PACKAGE_FILE"; }
''' + function + '\nawg_ensure_legacy_command\n'
            environment = dict(os.environ, PACKAGE_FILE=str(binary) if owned else '/other/tool')
            result = subprocess.run(['sh', '-s'], input=script, text=True, capture_output=True, env=environment)
            if owned and handler and not existing:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(alias.is_symlink())
                self.assertEqual(alias.readlink(), binary)
                self.assertEqual((root / 'state/legacy-awg-command').read_text().strip(), str(binary))
                subprocess.run(['sh', str(alias)], check=True, capture_output=True)
            else:
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(alias.is_symlink())
                if existing:
                    self.assertEqual(alias.read_text(), 'keep-user-file')

    def test_links_the_package_owned_legacy_tool(self):
        self.run_fixture()

    def test_refuses_unowned_binary(self):
        self.run_fixture(owned=False)

    def test_refuses_mismatched_netifd_handler(self):
        self.run_fixture(handler=False)

    def test_preserves_an_existing_command(self):
        self.run_fixture(existing=True)


if __name__ == '__main__':
    unittest.main()
