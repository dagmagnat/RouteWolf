"""Verify DNS answer parsing and client lookups without changing host routes."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'luci-app-routewolf/root/usr/libexec/routewolf-ui/youtube.sh'


class YouTubeDiagnosticsTests(unittest.TestCase):
    def test_ignores_dns_server_and_reads_all_answer_addresses(self):
        source = SCRIPT.read_text(encoding='utf-8')
        function = source[source.index('answer_addresses()'):source.index('\ndns=')]
        for answer in (
            'Server: router\nAddress: 192.168.31.1#53\n\nName: video.googlevideo.com\n'
            'Address: 203.0.113.7\nAddress: 203.0.113.8\nAddress: 2001:db8::1\n',
            'Server: router\nAddress 1: 192.168.31.1\n\nName: video.googlevideo.com\n'
            'Address 1: 203.0.113.7\nAddress 2: 203.0.113.8\nAddress 3: 2001:db8::1\n',
        ):
            with self.subTest(answer=answer):
                result = subprocess.run(['sh', '-c', function + '\nanswer_addresses'],
                                        input=answer, text=True, capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines(), ['203.0.113.7', '203.0.113.8'])

    def test_client_route_check_uses_ingress_and_mark_and_exact_set_membership(self):
        fixture = r'''
uci() { [ "$*" != '-q get network.lan.ipaddr' ] || echo 192.168.31.1; }
ubus() { echo '{"l3_device":"br-lan"}'; }
jsonfilter() { echo br-lan; }
nslookup() {
    printf 'Server: router\nAddress: 192.168.31.1#53\n\nName: %s\nAddress: 203.0.113.7\n' "$1"
}
nft() {
    printf '%s\n' "$*" >> nft.log
    if [ "$*" = 'get element inet routewolf_subscription active_lans { "br-lan" }' ]; then
        [ "$fixture" = subscription ]
        return
    fi
    [ "$*" = 'get element inet fw4 vpn_domains { 203.0.113.7 }' ]
}
ip() {
    if [ "$*" = '-4 rule show' ]; then
        [ "$fixture" = native ] || echo '92: from all fwmark 0x2000000/0x2000000 lookup 190'
    else
        printf 'IP %s\n' "$*"
    fi
}
cat() {
    [ "$*" != /etc/routewolf-subscription/mode ] || { echo routewolf; return; }
    command cat "$@"
}
'''
        with tempfile.TemporaryDirectory() as directory:
            source = SCRIPT.read_text(encoding='utf-8')
            for name, mark in (('native', '0x1'), ('subscription', '0x02000001'), ('inactive', '0x1')):
                with self.subTest(policy=name):
                    result = subprocess.run(['sh', '-s', '--', '192.168.31.99'],
                                            input=f'fixture={name}\n' + fixture + source,
                                            cwd=directory, text=True, capture_output=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    lookup = f'-4 route get 203.0.113.7 from 192.168.31.99 iif br-lan mark {mark}'
                    self.assertIn(lookup, result.stdout)
                    self.assertIn('membership: vpn_domains', result.stdout)
                    self.assertEqual('no active routing lease' in result.stdout, name == 'inactive')
            self.assertNotIn('192.168.31.1 }', Path(directory, 'nft.log').read_text())

    def test_rejects_invalid_client_address(self):
        result = subprocess.run(['sh', str(SCRIPT), '192.168.31.999'],
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 2, result.stderr)
