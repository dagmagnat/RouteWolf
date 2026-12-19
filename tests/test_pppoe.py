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

    def test_wan_event_accepts_any_default_device_without_reading_protocol(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        fixture = '''
DEV=awg0
uci() { return 1; }
ubus() { [ "$2" = network.interface.provider_connection ]; }
jsonfilter() {
    case "$2" in '@.up') echo "$up" ;; '@.l3_device') echo "$fixture_device" ;; esac
}
ip() { case "$1" in -4) printf '%s\\n' "$route4" ;; -6) printf '%s\\n' "$route6" ;; esac; }
'''
        for device, route4, route6, up, expected in [
            ('ppp-fiber', 'default dev ppp-fiber scope link', '', 'true', 0),
            ('wwan0', 'default via 192.0.2.1 dev wwan0', '', 'true', 0),
            ('wlan-sta', '', 'default via fe80::1 dev wlan-sta', 'true', 0),
            ('eth2', 'default via 192.0.2.1 dev eth1 metric 10\ndefault dev eth2 metric 20', '', 'true', 0),
            ('eth3', 'default\n nexthop via 192.0.2.1 dev eth1 weight 1\n nexthop dev eth3 weight 1', '', 'true', 0),
            ('awg0', 'default dev awg0', '', 'true', 1),
            ('eth1', 'default dev eth1 linkdown', '', 'true', 1),
            ('br-lan', 'default dev ppp-fiber', '', 'true', 1),
            ('ppp-fiber', 'default dev ppp-fiber', '', 'false', 1),
            ('ppp-fiber', '', '', 'true', 1),
        ]:
            with self.subTest(device=device, route4=route4, route6=route6):
                result = self.run_shell(functions+fixture+
                    f"\nup={up}\nfixture_device={device}\nroute4='{route4}'\nroute6='{route6}'\nwan_event provider_connection\n")
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_existing_secondary_exit_detected_after_primary_disconnect(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        result = self.run_shell(functions+'''
UPLINK_STATE=state
ip() {
    if [ "$1" = -4 ]; then
        [ "$primary" != up ] || echo 'default dev ppp-fiber metric 10'
        echo 'default dev wwan0 metric 20'
    fi
}
primary=up
remember_uplinks || exit 2
uplink_changed && exit 3
primary=down
uplink_changed || exit 4
remember_uplinks || exit 5
uplink_changed && exit 6
exit 0
''')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_busy_watchdog_rechecks_wan_once_after_release(self):
        prefix, dispatch = WATCHDOG.rsplit('\ncase "$1" in\n', 1)
        fixture = """
TYPE=awg
DEV=awg0
LOCK=lock
UNHEALTHY=unhealthy
mkdir lock
echo awg0 >unhealthy
wan_event() { return 0; }
uplink_changed() { return 0; }
remember_uplinks() { :; }
wan_ready() { return 0; }
route_repair() { :; }
ensure_boot_enabled() { :; }
check_or_defer() { echo probe; }
sleep() {
    [ -d lock.retry ] || exit 3
    echo waiting
    rmdir lock || exit 4
}
"""
        for action in ('wan-up', 'wan-down'):
            for occupied in (False, True):
                with self.subTest(action=action, occupied=occupied):
                    code = prefix + fixture + ('mkdir lock.retry\n' if occupied else '')
                    code += f'set -- {action} fiber\ncase "$1" in\n' + dispatch
                    result = self.run_shell(code)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.splitlines(), [] if occupied else ['waiting', 'probe'])

    def test_wan_missing_defers_without_restarting_vpn(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        result = self.run_shell(functions+'''
TYPE=awg
DEV=awg0
UNHEALTHY=unhealthy
lock_or_exit() { :; }
remember_uplinks() { :; }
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
remember_uplinks() { :; }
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
        code = code.replace('/usr/sbin/routewolf-watchdog.sh', 'watchdog')
        code = code.replace('/etc/init.d/routewolf-route', 'route_init')
        code = code.replace('/tmp/routewolf-final-', './final-')
        fixture = '''
printf '#!/bin/sh\\nexit 0\\n' > route.sh
chmod +x route.sh
sleep() { :; }
route_init() { :; }
watchdog() { [ "$1" = uplink-ready ] && [ "$WAN" = yes ]; }
ip() {
    case "$*" in
        'rule show') echo '100: from all fwmark 0x1/0x1 lookup vpn' ;;
        *'route show'*default) [ "$WAN" != no ] && echo 'default dev pppoe-wan'; return 0 ;;
    esac
}
dnsmasq() { return 0; }
nft() { return 0; }
timeout() { shift; "$@"; }
dns_attempts=0
nslookup() {
    dns_attempts=$((dns_attempts+1))
    if [ "$DNS" = delayed ]; then [ "$dns_attempts" -ge 3 ]; else [ "$DNS" = yes ]; fi
}
msgc() { echo "$2"; }
'''
        for wan, dns, expected in [('no','yes',1), ('yes','no',1), ('yes','yes',0), ('yes','delayed',0)]:
            script = fixture+code+f'\nWAN={wan}\nDNS={dns}\nvalidate_routewolf_installation\n'
            if dns == 'delayed':
                script += '[ "$dns_attempts" = 3 ] || exit 2\n'
            result = self.run_shell(script)
            self.assertEqual(result.returncode, expected, result.stdout+result.stderr)
