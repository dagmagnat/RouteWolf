# Profile DNS policy and isolated real dnsmasq forwarding.
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

SOURCE = (Path(__file__).resolve().parents[1] /
          'luci-app-routewolf/root/usr/libexec/routewolf-ui/dns.sh').read_text(encoding='utf8')
FUNCTION = SOURCE[SOURCE.index('domains_for_mode()'):SOURCE.index('reset_rules()')]
LIST = '''nftset=/stream.test/4#inet#fw4#vpn_domains
nftset=/tv.stream.test/4#inet#fw4#rwui_e4
nftset=/own.test/4#inet#fw4#rwui_e4
nftset=/own.test/4#inet#fw4#rwui_d4
nftset=/own.test/4#inet#fw4#vpn_domains
'''


def render(mode, servers=' 10.77.0.1@awgui0 8.8.8.8@awgui0'):
    return subprocess.check_output(['sh','-ec', FUNCTION + 'domains_for_mode "$1" "$2"',
                                    'fixture', mode, servers], text=True, input=LIST)


class SplitDNS(unittest.TestCase):
    @unittest.skipUnless(Path('/.routewolf-test-container').exists(), 'isolated Linux only')
    def test_reload_permissions(self):
        with tempfile.TemporaryDirectory() as d:
            fn = SOURCE[SOURCE.index('allow_reload()'):SOURCE.index('files()')]
            script = fn + """
id() { echo 453; }
chmod 700 .
allow_reload .
allow_reload .
"""
            subprocess.run(['sh','-eu'], cwd=d, input=script, text=True, check=True)
            self.assertEqual(Path(d).stat().st_mode & 0o777, 0o710)
            self.assertEqual(Path(d).stat().st_gid, 453)

    def test_selective(self):
        rules = render('routewolf').splitlines()
        self.assertEqual(len(rules), 5)
        self.assertIn('server=/tv.stream.test/#', rules)
        self.assertIn('server=/own.test/8.8.8.8@awgui0', rules)
        self.assertIn('server=/stream.test/10.77.0.1@awgui0', rules)

    def test_inverse_and_full(self):
        rules = render('inverse', ' 10.1.1.1@rwsub0')
        self.assertIn('server=/*t/10.1.1.1@rwsub0', rules)
        self.assertIn('server=/stream.test/#', rules)
        self.assertIn('server=/tv.stream.test/10.1.1.1@rwsub0', rules)
        full = render('full',' 10.1.1.1@tunrwb').splitlines()
        self.assertEqual(len(full), 36)
        self.assertIn('server=/*t/10.1.1.1@tunrwb',full)
        self.assertIn('server=/*9/10.1.1.1@tunrwb',full)

    def test_no_lease_clears_old_rules(self):
        with tempfile.TemporaryDirectory() as d:
            script = SOURCE.split('\ncase "${1:-}" in')[0] + '''
run=.
servers=./servers
ubus() { echo reload >signal; }
select_path() { return 1; }
echo server=/#/10.77.0.1@awgui0 > "$servers"
sync_servers
test ! -s "$servers"
cat signal
'''
            self.assertEqual(subprocess.check_output(['sh','-e'], input=script, text=True, cwd=d), 'reload\n')

    @unittest.skipUnless(Path('/.routewolf-test-container').exists(), 'isolated Linux only')
    def test_actual_split_and_reset(self):
        with tempfile.TemporaryDirectory() as d:
            servers = Path(d)/'servers'
            servers.write_text('')
            Path(d).chmod(0o755)
            children = []
            def start(port,*args):
                proc = subprocess.Popen(['dnsmasq','-k','-C','/dev/null','--no-resolv','--no-hosts',
                                         '--bind-interfaces','--listen-address=127.0.0.1',
                                         '--cache-size=0','--pid-file=',f'--port={port}',*args])
                children.append(proc)
                time.sleep(.15)
                self.assertIsNone(proc.poll())
                return proc
            try:
                start(49554,'--address=/#/192.0.2.1')
                start(49555,'--address=/#/192.0.2.2')
                front=start(49556,'--server=127.0.0.1#49554',f'--servers-file={servers}')
                for mode, answers in [('routewolf','121'),('inverse','212'),('full','222'),('', '111')]:
                    servers.write_text(render(mode,' 127.0.0.1#49555@lo') if mode else '')
                    front.send_signal(1)
                    time.sleep(.15)
                    for name, digit in zip(('iptv.test','cdn.stream.test','tv.stream.test'),answers):
                        out=subprocess.check_output(['nslookup','-type=A',name,'127.0.0.1:49556'],
                                                    text=True,timeout=5)
                        self.assertIn('192.0.2.'+digit, out, (mode,name,out))
            finally:
                for proc in children:
                    proc.terminate()
                    proc.wait(timeout=3)
