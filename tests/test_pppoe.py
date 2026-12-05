"""Control-flow regressions; real packet routing remains covered by stability CI."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
INSTALLER = (ROOT/'routewolf-install.sh').read_text(encoding='utf-8')
WATCHDOG = (ROOT/'runtime/routewolf-watchdog.sh').read_text(encoding='utf-8')

def function(name):
    start = INSTALLER.index(name+'() {')
    return INSTALLER[start:INSTALLER.index('\n}\n', start)+3]

class PPPoETests(unittest.TestCase):
    def run_shell(self, script):
        with tempfile.TemporaryDirectory() as directory:
            return subprocess.run(['sh', '-s'], input=script, cwd=directory,
                                  text=True, capture_output=True, timeout=10)

    def test_wan_event_accepts_ppp_routes_but_not_tunnel_or_lan(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        fixture = '''
uci() { echo "$proto"; }
ubus() { :; }
jsonfilter() { echo "$device"; }
ip() { echo "$route"; }
'''
        for proto, device, route, expected in [
            ('pppoe', 'pppoe-wan', 'default dev pppoe-wan scope link', 0),
            ('pppoe', 'pppoe-wan', 'default via 192.0.2.1 dev pppoe-wan', 0),
            ('dhcp', 'eth1', 'default via 192.0.2.1 dev eth1', 0),
            ('amneziawg', 'awg0', 'default dev awg0', 1),
            ('static', 'br-lan', 'default dev pppoe-wan', 1),
            ('pppoe', 'pppoe-wan', '', 1),
        ]:
            with self.subTest(proto=proto, route=route):
                result = self.run_shell(functions+fixture+
                    f"\nproto={proto}\ndevice={device}\nroute='{route}'\nwan_event wan\n")
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_wan_missing_defers_without_restarting_vpn(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        result = self.run_shell(functions+'''
TYPE=awg
DEV=awg0
UNHEALTHY=unhealthy
lock_or_exit() { :; }
wan_ready() { return 1; }
fail_open_cleanup() { echo fail-open; }
log() { :; }
ensure_boot_enabled() { echo unexpected; }
restart_selected() { echo unexpected; }
run_check
cat unhealthy
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['fail-open', 'awg0'])

    def test_successful_health_check_clears_failure_and_repairs(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        result = self.run_shell(functions+'''
TYPE=awg
DEV=awg0
UNHEALTHY=unhealthy
echo awg0 > unhealthy
lock_or_exit() { :; }
wan_ready() { return 0; }
ensure_boot_enabled() { :; }
check_or_defer() { echo probe; }
route_repair() { if [ -f unhealthy ]; then echo withheld; else echo restored; fi; }
run_check
''')
        self.assertEqual(result.stdout.splitlines(), ['withheld', 'probe', 'restored'])

    def test_mtu_does_not_restart_network(self):
        result = self.run_shell(function('mtu_set')+'''
valid_mtu() { return 0; }
uci() { [ "$1" != -q ] || echo amneziawg; }
apply_mtu_to_dev() { echo "$1:$2"; }
CONF=nonexistent
repair_route() { echo repaired; }
mtu_set 1280
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('awg0:1280', result.stdout)
        self.assertNotIn('/etc/init.d/network', function('mtu_set'))

    def test_install_validation_requires_wan_and_working_dns(self):
        code = function('validate_routewolf_installation')
        code = code.replace('/usr/sbin/routewolf-route.sh', './route.sh')
        code = code.replace('/etc/init.d/routewolf-route', 'route_init')
        code = code.replace('/tmp/routewolf-final-', './final-')
        fixture = '''
printf '#!/bin/sh\\nexit 0\\n' > route.sh
chmod +x route.sh
sleep() { :; }
route_init() { :; }
ip() {
    case "$*" in
        'rule show') echo '100: from all fwmark 0x1/0x1 lookup vpn' ;;
        *'route show'*default) [ "$WAN" != no ] && echo 'default dev pppoe-wan'; return 0 ;;
    esac
}
dnsmasq() { return 0; }
nft() { return 0; }
timeout() { shift; "$@"; }
nslookup() { [ "$DNS" = yes ]; }
msgc() { echo "$2"; }
'''
        for wan, dns, expected in [('no','yes',1), ('yes','no',1), ('yes','yes',0)]:
            result = self.run_shell(fixture+code+f'\nWAN={wan}\nDNS={dns}\nvalidate_routewolf_installation\n')
            self.assertEqual(result.returncode, expected, result.stdout+result.stderr)
