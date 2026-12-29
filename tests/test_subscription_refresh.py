"""Check the shared subscription timer without touching router settings."""

from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCHEDULE = ROOT / 'luci-app-routewolf/root/usr/libexec/routewolf-ui/subscription-refresh.sh'


class SubscriptionRefreshTests(unittest.TestCase):
    def test_waiting_backup_without_runtime_device(self):
        jobs = (SCHEDULE.parent / "jobs.sh").read_text(encoding="utf-8")
        fn = jobs.split("request_subscription_refresh() {", 1)[1].split("\n}", 1)[0]
        fn = fn.replace("/var/run/routewolf-ui-backup", "./runtime").replace("/tmp/routewolf-ui-nodes", "./catalog")
        fn = fn.replace("/etc/init.d/routewolf-ui-backup", "running")
        script = "request_subscription_refresh() {" + fn + """
}
state=.
running() { return 0; }
reason() { echo "$1"; }
uci() {
    case "$3" in
        *.backup_profile) echo aero ;;
        *.backup_device) echo rwsubb0 ;;
        *.source) cat backup-proxy/source ;;
        *.disabled) echo "$disabled" ;;
    esac
}
mkdir backup-proxy catalog
touch native-active catalog/aero.catalog
echo https://example.invalid > backup-proxy/source
disabled=0
request_subscription_refresh
test -f runtime/refresh-request
test ! -f catalog/aero.catalog
rm runtime/refresh-request
disabled=1
if request_subscription_refresh; then exit 1; fi
test ! -f runtime/refresh-request
"""
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run(["sh", "-eu"], input=script, cwd=directory, text=True, check=True, timeout=15)

    def test_interval_and_manual_request(self):
        script = SCHEDULE.read_text(encoding='utf-8') + '''
uci() {
    [ "${configured+x}" = x ] || return 1
    printf '%s\n' "$configured"
}
request=refresh-request
not_due() {
    if subscription_refresh_due "$@" "$request"; then
        printf '%s\n' 'Refresh became due too early' >&2
        exit 1
    fi
}
[ "$(subscription_interval)" = 3600 ]
not_due 3699 100
subscription_refresh_due 3700 100 "$request"
configured=5
not_due 399 100
subscription_refresh_due 400 100 "$request"
configured=15
not_due 400 100
subscription_refresh_due 1000 100 "$request"
subscription_refresh_due 100 -1 "$request"
configured=0
not_due 90000 100
not_due 90000 -1
touch "$request"
subscription_refresh_due 100 100 "$request"
for configured in '' 4 05 1441 999999999999 '5.5' 'abc'; do
    [ "$(subscription_interval)" = 3600 ]
done
configured=1440
[ "$(subscription_interval)" = 86400 ]
'''
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(['sh', '-eu'], cwd=directory, input=script,
                                    text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_monitor_retains_only_an_existing_lease_after_one_remote_failure(self):
        controller = (ROOT / 'subscription/controller.sh').read_text(encoding='utf-8')
        functions = controller[:controller.rindex('case "${1:-}"')]
        functions = functions.replace('/etc/init.d/routewolf ]', './routewolf ]')
        functions = functions.replace('/usr/libexec/routewolf-ui/subscription-refresh.sh', './schedule')
        mock = r'''
state=state
runtime=runtime
engine=engine_mock
remove_routing() { :; }
monotonic_seconds() { echo 100; }
ip() { return 0; }
renew_lease() { echo renew; }
clear_lease() { echo clear; }
result() { printf '%s\n' "$1"; }
engine_mock() { :; }
proxy_health() {
    set -- $probes
    response=$1
    shift
    probes="$*"
    return "$response"
}
sleep() { [ -n "$probes" ] || exit 0; }
probes="$*"
monitor
'''
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory)
            (fixture / 'state').mkdir()
            (fixture / 'state/mode').write_text('routewolf\n')
            (fixture / 'state/engine').write_text('xray\n')
            (fixture / 'state/source').write_text('')
            (fixture / 'routewolf').write_bytes(b'#!/bin/sh\n')
            (fixture / 'routewolf').chmod(0o755)
            available = ['renew', 'Proxy available']
            fallback = ['clear', 'WAN fallback: no reachable proxy']
            cases = (
                (['10'], fallback),
                (['0', '10', '0'], available * 2),
                (['0', '10', '10', '0'], available + fallback + available),
                (['0', '11'], available + ['clear', 'WAN fallback: xray unavailable']),
            )
            for probes, expected in cases:
                with self.subTest(probes=probes):
                    result = subprocess.run(['sh', '-s', '--', *probes], cwd=directory,
                                            input=functions + mock, text=True,
                                            capture_output=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.splitlines(), expected)
