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

    def test_snapshot_matches_only_original_client_https_and_nat_reply(self):
        source = SCRIPT.read_text(encoding='utf-8')
        functions = source[source.index('tv_connections()'):source.index('show_tv_connections()')]
        def flow(proto, client, destination, port, nat):
            return (f'ipv4 2 {proto} 17 30 src={client} dst={destination} sport=50000 dport={port} '
                    f'src={destination} dst={nat} sport={port} dport=50000 [ASSURED] mark=0\n')
        tv = '192.168.1.15'
        video = '203.0.113.8'
        tunnel = '10.77.2.12'
        session = flow('udp', tv, video, 443, tunnel)
        data = (session * 2 + flow('tcp', tv, video, 443, '192.0.2.2') +
                flow('udp', tv, video, 53, tunnel) + flow('tcp', '192.168.1.150', video, 443, tv))
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, 'connections').write_text(data, encoding='ascii')
            result = subprocess.run(['sh', '-c', functions + f'\ntv_connections {tv} connections'],
                                    cwd=directory, capture_output=True, text=True, check=True)
        self.assertEqual(result.stdout.splitlines(), [f'udp {video} {tunnel}', f'tcp {video} 192.0.2.2'])

    def test_disabled_watchdog_is_idle_and_boot_checks_once(self):
        source = (ROOT / 'runtime/routewolf-watchdog.sh').read_text(encoding='utf-8')
        functions, dispatch = source.rsplit('\ncase "$1" in\n', 1)
        fixture = """
lock_or_exit() { echo lock; }
sleep() { echo sleep "$@"; }
ensure_boot_enabled() { :; }
wan_ready() { :; }
remember_uplinks() { :; }
route_repair() { echo repair; }
check_or_defer() { echo probe; }
UNHEALTHY=unused
"""
        for kind, action, expected in [('none', 'check', []), ('awg', 'boot', ['lock', 'sleep 30', 'repair', 'probe', 'repair'])]:
            with self.subTest(action=action), tempfile.TemporaryDirectory() as directory:
                script = functions + fixture + f'TYPE={kind}\nDEV=awgui0\ncase "$1" in\n' + dispatch
                result = subprocess.run(['sh', '-s', '--', action], input=script, cwd=directory,
                                        text=True, capture_output=True, timeout=5, check=True)
                self.assertEqual(result.stdout.splitlines(), expected)

    def test_rejects_invalid_client_address(self):
        result = subprocess.run(['sh', str(SCRIPT), '192.168.31.999'],
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 2, result.stderr)

    def test_awg_probe_uses_and_removes_an_isolated_ipv4_route(self):
        source = (ROOT / 'runtime/routewolf-watchdog.sh').read_text(encoding='utf-8')
        functions = source.split('\ncase "$1" in\n', 1)[0]
        fixture = r'''
DEV=awgui0
ip() {
    printf '%s\n' "$*" >> ip.log
    case "$*" in
        '-4 rule show')
            if [ "$scenario" = collision ]; then echo '96: from all lookup 196'; fi
            ;;
        '-4 rule add '*)
            [ "$scenario" != unsupported ]
            ;;
    esac
}
curl() { [ "$scenario" = healthy ]; }
ping() { return 1; }
'''
        route_add = '-4 route add default dev awgui0 table 196'
        route_delete = '-4 route del default dev awgui0 table 196'
        rule_add = '-4 rule add priority 96 oif awgui0 table 196'
        rule_delete = '-4 rule del priority 96 oif awgui0 table 196'
        scenarios = (
            ('healthy', 0, [route_add, rule_add, rule_delete, route_delete]),
            ('unreachable', 1, [route_add, rule_add, rule_delete, route_delete]),
            ('unsupported', 2, [route_add, rule_add, route_delete]),
            ('collision', 2, []),
        )
        for name, code, changes in scenarios:
            with self.subTest(probe=name), tempfile.TemporaryDirectory() as directory:
                result = subprocess.run(['sh', '-s'], input=functions + fixture +
                                        f'\nscenario={name}\ncheck_awg_connectivity\n',
                                        cwd=directory, text=True, capture_output=True, timeout=5)
                self.assertEqual(result.returncode, code, result.stderr)
                operations = Path(directory, 'ip.log').read_text().splitlines()
                self.assertEqual([op for op in operations if ' show' not in op], changes)
