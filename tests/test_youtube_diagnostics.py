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
    [ "$*" = 'get element inet fw4 vpn_domains { 203.0.113.7 }' ]
}
ip() { printf 'IP %s\n' "$*"; }
'''
        with tempfile.TemporaryDirectory() as directory:
            source = SCRIPT.read_text(encoding='utf-8')
            result = subprocess.run(['sh', '-s', '--', '192.168.31.99'],
                                    input=fixture + source, cwd=directory, text=True,
                                    capture_output=True, timeout=10)
            calls = Path(directory, 'nft.log').read_text()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('-4 route get 203.0.113.7 from 192.168.31.99 iif br-lan mark 0x1', result.stdout)
        self.assertIn('membership: vpn_domains', result.stdout)
        self.assertNotIn('192.168.31.1 }', calls)

    def test_rejects_invalid_client_address(self):
        result = subprocess.run(['sh', str(SCRIPT), '192.168.31.999'],
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 2, result.stderr)
