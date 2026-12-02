"""Exact fork build selection and all-files integrity before executing an installer."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'routewolf-install.sh').read_text(encoding='utf-8')


def definitions():
    names = re.findall(r'^(routewolf_xwrt_\w+)\(\) [({]', SOURCE, re.M)
    result = []
    for name in names:
        start = SOURCE.index(name + '() ')
        end = SOURCE.index('\n}' if SOURCE[start:].startswith(name + '() {') else '\n)', start) + 2
        result.append(SOURCE[start:end])
    return '\n'.join(result)


class XwrtAwgCatalogTests(unittest.TestCase):
    def run_case(self, action='identity', **changes):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'release').write_text("DISTRIB_ID='%s'\nDISTRIB_RELEASE='%s'\nDISTRIB_TARGET='%s'\nDISTRIB_ARCH='%s'\n" % (
                changes.get('distribution', 'X-WRT'), changes.get('release', '26.10_b202611201234'),
                changes.get('target', 'ramips/mt7620'), changes.get('arch', 'mipsel_24kc')))
            (root/'board').write_text(changes.get('board', 'xiaomi,miwifi-r3'))
            source = definitions().replace('/etc/openwrt_release', str(root/'release').replace('\\', '/'))
            source = source.replace('/tmp/sysinfo/board_name', str(root/'board').replace('\\', '/'))
            source = source.replace('/etc/routewolf', str(root/'state').replace('\\', '/'))
            source = source.replace('/tmp/routewolf-xwrt-awg.', str(root/'stage.').replace('\\', '/'))
            source = source.replace('    cd / || exit 1', '    cd "$TEST_ROOT" || exit 1')
            source = source.replace('/etc/ssl/certs/ca-certificates.crt', (root/'ca.crt').as_posix())
            source = source.replace('/usr/lib/opkg', (root/'opkg').as_posix())
            source = source.replace('/tmp/routewolf-xwrt-ca.', (root/'ca-stage.').as_posix())
            prelude = '''
uname() { echo "$TEST_UNAME"; }
opkg() {
 case "$1" in status) [ -z "$TEST_KERNEL" ] || echo "Version: $TEST_KERNEL" ;;
 *) echo MUTATION >> "$ACTIONS"; return 99 ;; esac
}
msg() { echo "$1"; }
msgc() { echo "$2"; }
'''
            tail = 'routewolf_xwrt_build ' + changes.get('argument', '')
            if action == 'base':
                start = SOURCE.index('check_repo() {')
                source += '\n' + SOURCE[start:SOURCE.index('\n}', start)+2]
                tail = '''
prepare_install_storage() { return 0; }
routewolf_xwrt_base_ready() { [ "$TEST_VERIFY" = 0 ]; }
routewolf_xwrt_prepare_ca() { return 0; }
pkg_update() { echo GENERIC_FEED >> "$ACTIONS"; return 0; }
check_repo
'''
            if action == 'ca':
                assets = root/'platforms/xwrt-r3-26.10'
                shutil.copytree(ROOT/'platforms/xwrt-r3-26.10', assets)
                if changes.get('corrupt'):
                    next(assets.glob('*.ipk')).write_bytes(b'corrupt package')
                (root/'opkg/info').mkdir(parents=True)
                (root/'opkg/status').write_text('Conffiles:\n preserved\n')
                tail = '''
routewolf_xwrt_base_ready() { [ "$TEST_VERIFY" = 0 ]; }
opkg() {
 if [ "$1" = status ]; then return 1; fi
 echo "LOCAL_INSTALL:$*" >> "$ACTIONS"
 return 0
}
routewolf_xwrt_prepare_ca
'''
            if action == 'fingerprints':
                original = b'original firmware component\n'
                (root/'component').write_bytes(original if not changes.get('corrupt') else b'changed')
                tail = "routewolf_xwrt_fingerprints() { echo '%s  component'; }\nroutewolf_xwrt_verify\n" % hashlib.sha256(original).hexdigest()
            if action == 'install':
                payload = b'fixture\n'
                installer = b'#!/bin/sh\necho INSTALL >> "$ACTIONS"\n'
                (root/'payload').write_bytes(payload)
                (root/'installer').write_bytes(installer)
                # Exercise loader transaction with small known fixtures, not a real package install.
                tail = '''
routewolf_xwrt_verify() { [ "$TEST_VERIFY" = 0 ]; }
routewolf_xwrt_assets() {
 echo '%s  payload'
 echo '%s  install-local.sh'
}
download_url_to_file() {
 echo "FETCH:$1" >> "$ACTIONS"
 case "$1" in */payload) cp "$TEST_ROOT/payload" "$2" ;;
 *) cp "$TEST_ROOT/installer" "$2" ;;
 esac
 [ "$TEST_CORRUPT" != 1 ] || echo corrupt >> "$2"
}
routewolf_xwrt_install_awg
''' % (hashlib.sha256(payload).hexdigest(), hashlib.sha256(installer).hexdigest())
            env = dict(os.environ, TEST_ROOT=root.as_posix(), SCRIPT_DIR=root.as_posix(),
                       ACTIONS=(root/'actions').as_posix(), ROUTEWOLF_BRANCH='testing',
                       TEST_UNAME=changes.get('kernel_release', '6.18.64'),
                       TEST_KERNEL=changes.get('kernel', '6.18.64~3184648b45779bbd00eb79855ba7b3a3-r1'),
                       TEST_VERIFY=str(changes.get('verify', 0)), TEST_CORRUPT=str(changes.get('corrupt', 0)))
            result = subprocess.run(['sh', '-s'], input=prelude+source+'\n'+tail,
                                    text=True, capture_output=True, env=env, timeout=15)
            return result, (root/'actions').read_text() if (root/'actions').exists() else ''

    def test_only_exact_board_firmware_arch_and_kernel_are_selected(self):
        result, actions = self.run_case()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions, '')
        for mismatch in [dict(release='26.04_b202602280042'), dict(release='26.10_b202611201235'),
                         dict(release='26.10'), dict(distribution='OpenWrt'), dict(board='xiaomi,miwifi-mini'),
                         dict(target='ramips/mt76x8'), dict(arch='mips_24kc'),
                         dict(kernel_release='6.12.74'), dict(kernel='6.18.64~different-r1')]:
            with self.subTest(mismatch=mismatch):
                result, actions = self.run_case(**mismatch)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(actions, '')
        result, _ = self.run_case(kernel='')  # X-Wrt strips original OPKG records.
        self.assertEqual(result.returncode, 0, result.stderr)
        result, _ = self.run_case(release='26.04_b202602280042', argument='26.10_b202611201234')
        self.assertNotEqual(result.returncode, 0)  # Caller cannot override the actual firmware.

    def test_old_firmware_never_downloads_or_installs_the_new_module(self):
        result, actions = self.run_case(action='install', release='26.04_b202602280042')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, '')

    def test_all_assets_are_verified_before_execution_and_channel_is_preserved(self):
        result, actions = self.run_case(action='install')
        self.assertEqual(result.returncode, 0, result.stdout+result.stderr)
        self.assertEqual(actions.count('INSTALL\n'), 1)
        self.assertIn('/testing/packages/x-wrt/', actions)
        self.assertNotIn('/main/', actions)
        result, actions = self.run_case(action='install', corrupt=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('INSTALL\n', actions)

    def test_changed_firmware_files_prevent_downloads(self):
        result, actions = self.run_case(action='install', verify=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, '')

    def test_real_checksum_gate_rejects_a_modified_firmware_component(self):
        result, _ = self.run_case(action='fingerprints')
        self.assertEqual(result.returncode, 0, result.stderr)
        result, _ = self.run_case(action='fingerprints', corrupt=1)
        self.assertNotEqual(result.returncode, 0)

    def test_catalog_pins_every_published_installer_and_package(self):
        start = SOURCE.index("routewolf_xwrt_assets() {")
        text = SOURCE[start:SOURCE.index('\n}', start)]
        entries = re.findall(r'^([0-9a-f]{64})  (\S+)$', text, re.M)
        self.assertEqual(len(entries), 7)
        folder = ROOT/'packages/x-wrt/26.10_b202611201234/ramips-mt7620/r1'
        for expected, name in entries:
            self.assertEqual(hashlib.sha256((folder/name).read_bytes()).hexdigest(), expected, name)

    def test_missing_ca_uses_only_verified_local_architecture_independent_packages(self):
        result, actions = self.run_case(action='ca')
        self.assertEqual(result.returncode, 0, result.stdout+result.stderr)
        self.assertIn('LOCAL_INSTALL:-f ', actions)
        self.assertIn('ca-bundle_20241223-1_all.ipk', actions)
        self.assertNotIn('FETCH:', actions)
        result, actions = self.run_case(action='ca', corrupt=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, '')
        result, actions = self.run_case(action='ca', verify=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, '')

    def test_known_fork_never_falls_back_to_other_feeds_if_files_changed(self):
        result, actions = self.run_case(action='base')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions, '')
        result, actions = self.run_case(action='base', verify=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, '')
        result, actions = self.run_case(action='base', release='24.10.8', distribution='OpenWrt')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('GENERIC_FEED', actions)
