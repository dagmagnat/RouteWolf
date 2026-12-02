"""Exercise the opt-in classifier, lease expiry and WAN isolation."""
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT/'luci-app-routewolf/root/usr/libexec/routewolf-ui/services.sh').read_text(encoding='utf-8')
FUNCTIONS = SOURCE.rsplit('\ncase "${1:-}"', 1)[0]
LIB = ROOT/'luci-app-routewolf/root/usr/libexec/routewolf-ui'


def definitions(root):
    return FUNCTIONS.replace('/etc/routewolf/lists/', root.as_posix()+'/library/').replace(
        '/usr/share/routewolf/library/', root.as_posix()+'/library/')


def fixture(root):
    (root/'library').mkdir()
    (root/'library/domains.lst').write_text('youtube.com\ngooglevideo.com\nt.me\nopenai.com\n')
    (root/'library/ipv4.lst').write_text('91.108.4.0/22\n')
    (root/'plan').write_text('1|youtube|pool|profile1\n2|telegram|wan|\n3|ai|main|\n')


class ServiceUnitTests(unittest.TestCase):
    def test_domain_and_ip_categories_render_separate_tcp_and_udp_policy(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            fixture(path)
            script = definitions(path)+f'\nlib="{LIB.as_posix()}"\nrender "{path.as_posix()}" br-lan\n'
            result = subprocess.run(['sh', '-s'], input=script, encoding='utf-8', capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            nft = (path/'body.nft').read_text()
            self.assertIn('0x10010000', nft)
            self.assertIn('0x40000000', nft)
            self.assertIn('iifname @live1', nft)
            self.assertNotIn('dport', nft)  # IPv4 services include both TCP and UDP, all ports.
            self.assertNotIn('set d3', nft)  # Main-profile categories leave existing classification alone.
            self.assertIn('91.108.4.0/22', nft)
            self.assertIn('nftset=/youtube.com/4#inet#routewolf_services#d1', (path/'dns.conf').read_text())

    def test_handshake_health_rejects_absent_stale_and_future_timestamps(self):
        for timestamp, good in ((0, False), (800, False), (1001, False), (950, True)):
            result = subprocess.run(['sh', '-s'], input=FUNCTIONS+f'''
date() {{ echo 1000; }}
awg() {{ echo "synthetic-public-key {timestamp}"; }}
healthy aws12345678
''', encoding='utf-8', capture_output=True, timeout=10)
            self.assertEqual(result.returncode == 0, good, result.stderr)


@unittest.skipUnless(Path('/.routewolf-test-container').exists(), 'isolated NET_ADMIN container required')
class ServicePacketTests(unittest.TestCase):
    def cmd(self, *args):
        return subprocess.run(args, text=True, capture_output=True, check=True, timeout=10).stdout

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        fixture(self.root)
        self.cmd('ip', 'link', 'add', 'rws-test-lan', 'type', 'veth', 'peer', 'name', 'rws-test-client')
        for dev in ('rws-test-lan', 'rws-test-client'):
            self.cmd('ip', 'link', 'set', dev, 'up')
        for dev, address in (('rws-test-wan', '198.18.11.1/24'), ('rws-test-vpn', '198.18.12.1/24')):
            self.cmd('ip', 'link', 'add', dev, 'type', 'dummy')
            self.cmd('ip', 'link', 'set', dev, 'up')
            self.cmd('ip', 'addr', 'add', address, 'dev', dev)
        self.cmd('ip', '-4', 'route', 'add', '203.0.113.11/32', 'dev', 'rws-test-wan')
        script = definitions(self.root)+f'''
lib="{LIB.as_posix()}"
state="{self.root.as_posix()}"
render "$state" rws-test-lan
load_policy "$state"
'''
        result = subprocess.run(['sh', '-s'], input=script, text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.cmd('nft', 'add', 'chain', 'inet', 'routewolf_services', 'audit',
                 '{ type filter hook prerouting priority -138; policy accept; }')
        for mark in ('0x10010000', '0x30010000', '0x40000000', '0'):
            self.cmd('nft', 'add', 'rule', 'inet', 'routewolf_services', 'audit',
                     'iifname', 'rws-test-lan', 'ip', 'saddr', '192.0.2.2',
                     'meta', 'l4proto', 'udp', 'meta', 'mark', mark, 'counter')
        self.cmd('nft', 'add', 'element', 'inet', 'routewolf_services', 'd1', '{ 203.0.113.11 }')

    def tearDown(self):
        script = FUNCTIONS+f'\nstate="{self.root.as_posix()}"\nstop\n'
        subprocess.run(['sh', '-s'], input=script, text=True, capture_output=True, timeout=10)
        subprocess.run(['ip', 'link', 'del', 'rws-test-lan'], capture_output=True)
        for dev in ('rws-test-wan', 'rws-test-vpn'):
            subprocess.run(['ip', 'link', 'del', dev], capture_output=True)
        self.temp.cleanup()

    def send_udp(self, destination):
        def mac(dev):
            return bytes.fromhex(Path('/sys/class/net/'+dev+'/address').read_text().strip().replace(':', ''))
        payload = b'routewolf-service-test'
        udp = struct.pack('!HHHH', 40000, 443, 8+len(payload), 0)+payload
        header = struct.pack('!BBHHHBBH4s4s', 0x45, 0, 20+len(udp), 1, 0, 64, 17, 0,
                             socket.inet_aton('192.0.2.2'), socket.inet_aton(destination))
        words = sum(struct.unpack('!10H', header))
        while words >> 16:
            words = (words & 65535)+(words >> 16)
        header = header[:10]+struct.pack('!H', (~words)&65535)+header[12:]
        with socket.socket(socket.AF_PACKET, socket.SOCK_RAW) as sock:
            sock.bind(('rws-test-client', 0))
            sock.send(mac('rws-test-lan')+mac('rws-test-client')+bytes.fromhex('0800')+header+udp)
        time.sleep(0.1)

    def counters(self):
        data = json.loads(self.cmd('nft', '-j', 'list', 'chain', 'inet', 'routewolf_services', 'audit'))
        return [e['counter']['packets'] for row in data['nftables'] if 'rule' in row for e in row['rule']['expr'] if 'counter' in e]

    def test_udp_is_classified_and_expired_tunnel_cannot_fall_through_to_wan(self):
        self.assertIn('dev rws-test-wan', self.cmd('ip', '-4', 'route', 'get', '203.0.113.11'))
        self.send_udp('203.0.113.11')
        self.assertEqual(self.counters()[0], 1)
        blocked = subprocess.run(['ip', '-4', 'route', 'get', '203.0.113.11', 'mark', '0x10010000'], capture_output=True)
        self.assertNotEqual(blocked.returncode, 0)
        self.cmd('ip', '-4', 'route', 'add', 'default', 'dev', 'rws-test-vpn', 'metric', '10', 'table', '221')
        self.assertIn('dev rws-test-vpn', self.cmd('ip', '-4', 'route', 'get', '203.0.113.11', 'mark', '0x30010000'))
        self.cmd('nft', 'add', 'element', 'inet', 'routewolf_services', 'live1', '{ "rws-test-lan" timeout 1s }')
        self.send_udp('203.0.113.11')
        self.assertEqual(self.counters()[1], 1)
        time.sleep(1.2)
        self.send_udp('203.0.113.11')
        self.send_udp('91.108.4.4')
        self.send_udp('198.51.100.20')
        counts = self.counters()
        self.assertEqual(counts, [2, 1, 1, 1])
        blocked = subprocess.run(['ip', '-4', 'route', 'get', '203.0.113.11', 'mark', '0x10010000'], capture_output=True)
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn('dev rws-test-wan', self.cmd('ip', '-4', 'route', 'get', '203.0.113.11'))
