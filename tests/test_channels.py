"""Keep testing updates isolated from stable users and preserve auto-update choice."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def helper(path):
    text = (ROOT / path).read_text(encoding='utf-8')
    start = text.index('routewolf_save_channel() {')
    return text[start:text.index('\n}', start)+2]


class ChannelTests(unittest.TestCase):
    def test_installer_and_updater_use_identical_channel_state_transaction(self):
        self.assertEqual(helper('update.sh'), helper('routewolf-install.sh'))

    def test_testing_is_manual_and_returning_to_main_restores_user_preference(self):
        for automatic in ('0', '1'):
            with self.subTest(automatic=automatic), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                (path/'update.conf').write_text('AUTO_CODE_UPDATES='+automatic+'\n')
                body = r'''
set -e
routewolf_save_channel testing "$TEST_ROOT"
routewolf_save_channel testing "$TEST_ROOT"
test "$(cat "$TEST_ROOT/channel")" = testing
grep -qx 'AUTO_CODE_UPDATES=0' "$TEST_ROOT/update.conf"
test "$(cat "$TEST_ROOT/testing-previous-auto")" = "$PREVIOUS"
routewolf_save_channel main "$TEST_ROOT"
test "$(cat "$TEST_ROOT/channel")" = main
grep -qx "AUTO_CODE_UPDATES=$PREVIOUS" "$TEST_ROOT/update.conf"
test ! -f "$TEST_ROOT/testing-previous-auto"
if routewolf_save_channel invalid "$TEST_ROOT"; then exit 1; fi
test "$(cat "$TEST_ROOT/channel")" = main
'''
                result = subprocess.run(['sh', '-s'], input=helper('update.sh')+'\n'+body,
                    encoding='utf-8', capture_output=True, timeout=10,
                    env=dict(os.environ, TEST_ROOT=path.as_posix(), PREVIOUS=automatic))
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_update_url_uses_persisted_channel_and_explicit_override(self):
        text = (ROOT/'update.sh').read_text(encoding='utf-8')
        prefix = text[:text.index('\nmode=check')]
        for stored, override, expected in (('testing', '', 'testing'), ('testing', 'main', 'main'), ('main', 'testing', 'testing'), ('', '', 'main')):
            with self.subTest(stored=stored, override=override), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                if stored:
                    (path/'channel').write_text(stored+'\n')
                script = prefix.replace('state=/etc/routewolf', 'state="$TEST_ROOT"')+'\nprintf "%s" "$mirrors"\n'
                env = dict(os.environ, TEST_ROOT=path.as_posix())
                env.pop('ROUTEWOLF_BRANCH', None)
                if override:
                    env['ROUTEWOLF_BRANCH'] = override
                result = subprocess.run(['sh', '-s'], input=script, encoding='utf-8', capture_output=True, timeout=10, env=env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, 'https://raw.githubusercontent.com/dagmagnat/RouteWolf/'+expected+'/releases')


if __name__ == '__main__':
    unittest.main()
