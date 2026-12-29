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

    def test_provider_devices_and_route_forms(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0]
        result = self.run_shell(functions + """
DEV=awg0
ubus() { echo mock; }
jsonfilter() {
    case "$2" in '@.up') echo true ;; '@.l3_device') echo "$l3" ;; '@.device') echo "$fallback" ;; esac
}
ip() {
    case "$*" in
        '-4 route get '*) echo "1.1.1.1 dev modem table $policy" ;;
        '-4 route show table 200 default') echo 'default dev modem' ;;
        '-4 route show table main default') echo "$v4" ;;
        '-4 route show table main 0.0.0.0/1') echo "$fixture_low" ;;
        '-4 route show table main 128.0.0.0/1') echo "$fixture_high" ;;
        '-6 route show table main default') echo "$v6" ;;
    esac
}
for l3 in eth1 eth0.35 pppoe-isp l2tp-isp pptp-isp phy0-sta0 usb0 wwan0 mbim0 ncm0 ppp0 dslite-wan map-wan 464-wan wg0 tun0; do
    v4="default dev $l3"
    wan_event isp || { echo "$l3"; exit 1; }
done
l3=wan6
v4=
v6='default from 2001:db8::/64 via fe80::1 dev wan6'
wan_event isp || exit 2
v6=
fixture_low='0.0.0.0/1 via 10.1.1.1 dev tun0'
fixture_high='128.0.0.0/1 via 10.1.1.1 dev tun1'
wan_ready && exit 3
fixture_high='128.0.0.0/1 via 10.1.1.1 dev tun0'
v4='default dev eth0.42'
[ "$(uplink_devices 4)" = "$(printf 'tun0\\neth0.42')" ] || exit 4
DEV=tun0
[ "$(uplink_devices 4)" = eth0.42 ] || exit 5
[ "$(uplink_devices 4 managed)" = tun0 ] || exit 6
fixture_low= fixture_high= v4= l3= fallback=modem policy=200
wan_event isp || exit 7
policy=99
wan_ready && exit 8
v4='default dev rwsub0'
wan_ready && exit 9
exit 0
""")
        self.assertEqual(result.returncode, 0, result.stdout+result.stderr)

    def test_probe_each_provider_including_backup_and_ipv6(self):
        functions = WATCHDOG.rsplit('\ncase "$1" in\n', 1)[0].replace('/tmp/routewolf-wan', './routewolf-wan')
        result = self.run_shell(functions + """
DEV=awgui0
ip() {
    case "$*" in
        '-4 route get '*) echo '1.1.1.1 dev pppoe-main' ;;
        '-6 route get '*) echo '2606:4700:4700::1111 dev ppp6' ;;
        '-4 route show table main default')
            echo 'default dev pppoe-main metric 10'
            echo 'default via 192.168.1.1 dev eth1 metric 20'
            echo 'default dev pptp-regional metric 30'
            echo 'default dev awgui0'
            echo 'default dev dead0 linkdown' ;;
        '-6 route show table main default') echo 'default dev ppp6' ;;
    esac
}
ping() {
    case "$1 $2 $3" in
        '-4 -I eth1'|'-6 -I ppp6') return 0 ;;
        *) return 1 ;;
    esac
}
curl() { case "$*" in *'if!pptp-regional '*) return 0 ;; *) return 1 ;; esac; }
scan_providers || exit 1
cut -d' ' -f1-4 routewolf-wan-status
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            '4 pppoe-main selected failed', '4 eth1 other ping',
            '4 pptp-regional other https', '6 ppp6 selected ping'])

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
schedule_scan() { :; }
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

    def test_late_tunnel_after_missed_modem_event(self):
        prefix, dispatch = WATCHDOG.rsplit('\ncase "$1" in\n', 1)
        fixture = """
TYPE=awg DEV=awgui0 UCI_IFACE=awgui0 LOCK=lock UNHEALTHY=unhealthy
echo awgui0 > unhealthy
wan_ready() { [ "$online" = yes ]; }
check_device() { [ "$device" = yes ]; }
check_or_defer() { echo probe; [ "$healthy" = yes ]; }
remember_uplinks() { echo saved; }
route_repair() { [ -e unhealthy ] || echo restored; }
restart_selected() { echo unexpected; }
log() { :; }
"""
        for action in ('recover', 'wan-up awgui0'):
            for online, device, healthy, expected in [
                ('no', 'yes', 'yes', []), ('yes', 'no', 'yes', []),
                ('yes', 'yes', 'no', ['probe']),
                ('yes', 'yes', 'yes', ['probe', 'saved', 'restored']),
            ]:
                code = prefix + fixture + f'walk() {{ case "$1" in\n' + dispatch + '\n}\n'
                code += f'online={online} device={device} healthy={healthy}\n(walk {action}) || exit 3\n'
                code += 'test -f unhealthy' if 'restored' not in expected else 'test ! -f unhealthy && (walk recover)'
                result = self.run_shell(code)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines(), expected)

    def test_upgrade_restores_missing_watchdog_jobs_once(self):
        migration = (ROOT/'runtime/routewolf-migrate.sh').read_text(encoding='utf-8')
        jobs = migration[migration.index('    # LuCI-only'):migration.index('    if ! cmp -s "$stage/cron"')]
        result = self.run_shell('stage=.\necho unrelated > cron\n' + jobs * 2 + 'cat cron\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[0], 'unrelated')
        self.assertEqual(len(result.stdout.splitlines()), 3)
        for job in result.stdout.splitlines()[1:]:
            self.assertIn(job, INSTALLER)

    def test_upgrade_shortens_only_stock_interval(self):
        migration = (ROOT/'runtime/routewolf-migrate.sh').read_text(encoding='utf-8')
        jobs = migration[migration.index('    # Upgrade only'):migration.index('    if ! cmp -s "$stage/cron"')]
        for old, expected in [(30, 15), (10, 10)]:
            entry = f'*/{old} * * * * /usr/sbin/routewolf-watchdog.sh check >/dev/null 2>&1'
            result = self.run_shell(f"stage=.\necho '{entry}' > cron\n" + jobs * 2 + 'cat cron\n')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(result.stdout.splitlines()), 2)
            self.assertEqual(result.stdout.splitlines()[0], entry.replace(str(old), str(expected), 1))

    def test_manual_probe_does_not_restart_or_claim_skipped_checks(self):
        prefix, dispatch = WATCHDOG.rsplit('\ncase "$1" in\n', 1)
        fixture = """
LOCK=lock
wan_ready() { [ "$status" != 11 ]; }
check_device() { [ "$DEV" = awgui0 ] && [ "$status" != 13 ]; }
check_awg_connectivity() { return "$status"; }
restart_selected() { echo unexpected; }
route_repair() { echo unexpected; }
"""
        for status in (0, 1, 2, 11, 12, 13):
            code = prefix + fixture + f'status={status}\n'
            if status == 12:
                code += 'mkdir lock\nstatus=0\n'
            result = self.run_shell(code + 'set -- probe awgui0\ncase "$1" in\n' + dispatch)
            self.assertEqual(result.returncode, status, result.stderr)
            self.assertEqual(result.stdout, '')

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
