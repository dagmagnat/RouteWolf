"""Exercise the backup worker with fake interfaces without touching host routes."""

from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


WORKER = (Path(__file__).resolve().parents[1] / 'luci-app-routewolf'
          / 'root/usr/libexec/routewolf-ui/backup.sh')
CONTROLLER = WORKER.parents[5] / 'subscription/controller.sh'


class LuCIBackupTests(unittest.TestCase):
    def test_failure_requires_twelve_seconds_and_restarts_after_success(self):
        source = WORKER.read_text(encoding='utf-8')
        function = source[source.index('primary_failure_pending()'):source.index('primary_recovery_ready()')]
        fixture = r'''
primary_failure_seconds=12
failed_since=
clock=100
cut() { echo "$clock"; }
primary_failure_pending
clock=111
primary_failure_pending
clock=112
if primary_failure_pending; then exit 4; fi
# A successful primary check clears the previous failure window in monitor().
failed_since=
clock=200
primary_failure_pending
clock=211
primary_failure_pending
clock=212
if primary_failure_pending; then exit 5; fi
'''
        result = subprocess.run(['sh', '-eu'], input=function + fixture, text=True,
                                capture_output=True, timeout=12)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_native_recovery_waits_for_handshake_and_keeps_reserve_lease(self):
        source = WORKER.read_text(encoding='utf-8')
        function = source[source.index('primary_recovery_ready()'):source.index('held_primary()')]
        fixture = r'''
primary=awgui1
primary_recovery_seconds=12
clock=100
cut() { echo "$clock"; }
can_keep_reserve() { return 0; }
renew() { echo "lease:$1"; }
release() { echo release; }
control_device() { echo "device:$1:$2"; }
link_active() { return 0; }
sleep() { clock=$((clock+1)); }
checks=0
primary_healthy() { checks=$((checks+1)); [ "$ready" = yes ] && [ "$checks" -ge 3 ]; }
ready=yes
recover_primary
echo "recovered:$checks"
ready=no
checks=0
if recover_primary; then exit 8; fi
echo "failed:$checks"
'''
        result = subprocess.run(['sh', '-eu'], input=function + fixture, text=True,
                                capture_output=True, timeout=12)
        self.assertEqual(result.returncode, 0, result.stderr)
        success, failure = result.stdout.split('recovered:15\n')
        self.assertIn('lease:primary_lans\nrelease', success)
        self.assertEqual(success.count('lease:active_lans'), 15)
        self.assertIn('failed:45', failure)
        self.assertNotIn('release', failure)

    def test_xray_preferred_node_releases_override_and_recovers(self):
        source = CONTROLLER.read_text(encoding='utf-8')
        function = source[source.index('xray_preferred()'):source.index('xray_select()')]
        script = function + r'''
runtime=.
printf '"rw-preferred-check"\n' > config.json
jsonfilter() { echo rw-vless-2; }
pidof() { echo 42; }
curl() {
    for arg; do [ "$arg" != + ] || exit 2; done
    printf '%s' "$response"
}
xray() { printf '%s\n' "$7" >> overrides; }
response=204
xray_preferred ./token 18683 example
xray_preferred ./token 18683 example
response=503
if xray_preferred ./token 18683 example; then exit 1; fi
response=204
xray_preferred ./token 18683 example
cat overrides
'''
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(['sh', '-eu'], input=script, cwd=directory,
                                    text=True, capture_output=True, timeout=12)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['rw-vless-2', '-r', 'rw-vless-2'])

    def test_auto_keeps_current_until_failure_and_returns_to_preferred(self):
        source = CONTROLLER.read_text(encoding='utf-8')
        function = source[source.index('xray_select()'):source.index('wait_ready()')]
        script = function + r'''
runtime=.
mkdir healthy
pidof() { echo 42; }
jsonfilter() {
    case "$4" in
        '@.outbounds[*].tag') printf 'rw-vless-1\nrw-vless-2\n' ;;
        *rw-preferred*) printf '%s' "$configured_preferred" ;;
        *outboundTag*) case "$4" in *vless-1*) echo rw-node-check-1 ;; *) echo rw-node-check-2 ;; esac ;;
        *inbounds*) case "$4" in *check-1*) echo 18801 ;; *) echo 18802 ;; esac ;;
    esac
}
curl() {
    input=$(cat)
    [ "$input" = 'proxy-user = "routewolf:secret"' ] || exit 8
    port=
    timeout=
    while [ "$#" -gt 0 ]; do
        case "$1" in
            *18801) port=1 ;;
            *18802) port=2 ;;
            --max-time) shift; timeout=$1 ;;
            +) exit 9 ;;
        esac
        shift
    done
    [ "$timeout" = "$expected_timeout" ] || exit 28
    [ -n "$port" ] && [ -f "healthy/$port" ] && printf 204
}
xray() { printf '%s\n' "$7" >> overrides; }
configured_preferred=
expected_timeout=6
touch healthy/2
xray_select ./token 18683 secret
expected_timeout=2
touch healthy/1
xray_select ./token 18683 secret
rm healthy/2
xray_select ./token 18683 secret
configured_preferred=rw-vless-2
touch healthy/2
xray_select ./token 18683 secret
rm healthy/1 healthy/2
if xray_select ./token 18683 secret; then exit 1; fi
cat overrides
'''
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(['sh', '-eu'], input=script, cwd=directory,
                                    text=True, capture_output=True, timeout=12)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['rw-vless-2', 'rw-vless-1', 'rw-vless-2'])

    def test_failover_and_primary_recovery(self):
        with tempfile.TemporaryDirectory(prefix='routewolf-backup-') as directory:
            work = shlex.quote(Path(directory).as_posix())
            worker, _, _ = WORKER.read_text(encoding='utf-8').rpartition('\ncase ')
            worker = (worker.replace('/var/run/routewolf-ui-backup', '$fixture/run')
                      .replace('/usr/libexec/routewolf-ui/subscription-refresh.sh', '"$fixture/subscription-refresh.sh"')
                      .replace('/tmp/routewolf-watchdog.lock', '$fixture/watchdog')
                      .replace('state=/etc/routewolf-ui', 'state=$fixture/state')
                      .replace('/tmp/routewolf-ui-job', '$fixture/job')
                      .replace('/usr/libexec/routewolf-ui/backup-proxy.sh', '"$fixture/backup-proxy.sh"')
                      .replace('$(cut -d. -f1 /proc/uptime)', '$((cycle*120))'))
            fixture = r'''
exec 3>&1
cycle=1
retry_primary_seconds=120
mkdir -p "$fixture/net/$fixture_primary"
read_settings() { dev="$fixture_device"; primary="$fixture_primary"; mode=routewolf; lan=lan; }
ensure_policy() { return 0; }
primary_healthy() { [ "$cycle" -eq 1 ] || [ "$cycle" -eq 7 ]; }
primary_failure_pending() { [ "$cycle" -le 3 ]; }
primary_recovery_ready() { return 0; }
duplicate_interface() { return 1; }
status() { printf '%s:%s\n' "$cycle" "$1"; }
setting() { if [ "$1" = active_profile ]; then echo test; fi; }
owned() { return 0; }
clear_primary_probe() { :; }
ip() { :; }
nft() { [ "$keep_xray" = 1 ]; }
link_active() { [ -d "$fixture/net/$1" ]; }
control_device() {
    if [ "$2" = start ]; then
        if [ -n "$(ls -A "$fixture/net")" ]; then
            if [ "$keep_xray" != 1 ] || [ "$1" != "$fixture_primary" ]; then
                printf 'overlap: %s\n' "$1" >&2
                exit 55
            fi
        fi
        mkdir "$fixture/net/$1"
        printf '%s:start:%s\n' "$cycle" "$1" >&3
    elif link_active "$1"; then
        [ "$block_stop" != "$cycle" ] || return 1
        rmdir "$fixture/net/$1"
        printf '%s:stop:%s\n' "$cycle" "$1" >&3
    fi
}
probe() { return 0; }
renew() { printf '%s:%s\n' "$cycle" "$1"; }
clear_lease() { :; }
sleep() {
    # Simulate the proxy's asynchronous health publication without advancing the outer loop.
    [ "$1" != 1 ] || return 0
    [ "$cycle" -lt 7 ] || exit 0
    cycle=$((cycle+1))
    if [ "$manual" = 1 ]; then
        if [ "$cycle" = 2 ]; then manual_off test || exit 32; fi
        if [ "$cycle" = 7 ]; then manual_on test || exit 33; fi
    fi
}
monitor
'''
            Path(directory, 'subscription-refresh.sh').write_bytes(
                WORKER.with_name('subscription-refresh.sh').read_bytes())
            engine = Path(directory, 'state', 'backup-proxy', 'engine')
            engine.parent.mkdir(parents=True)
            for primary, backup, keep_xray, manual in [('rwsub0', 'awgrwb', 0, False), ('awgui0', 'awgrwb', 0, False),
                                              ('awgui0', 'tunrwb', 0, False), ('awgui0', 'rwsubb0', 0, False),
                                              ('awgui0', 'rwsubb0', 1, False), ('awgui0', 'rwsubb0', 1, True)]:
                with self.subTest(primary=primary, backup=backup, keep_xray=keep_xray, manual=manual):
                    engine.write_text('xray\n' if keep_xray else 'sing-box\n', encoding='utf-8')
                    # Simulate the optional hourly refresh of a proxy backup.
                    Path(directory, 'backup-proxy.sh').write_text('exit 0\n', encoding='utf-8')
                    script = (f'fixture={work}\nfixture_primary={primary}\nfixture_device={backup}\n'
                              f'manual={int(manual)}\nkeep_xray={keep_xray}\nblock_stop={0 if keep_xray else 5}\n{worker}\n{fixture}')
                    result = subprocess.run(['sh'], input=script, text=True,
                                            capture_output=True, timeout=12)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn('overlap', result.stderr)
                    before = ['1:primary_lans'] if primary != 'rwsub0' else []
                    after = ['7:primary_lans'] if primary != 'rwsub0' else []
                    expected = [
                        *before, '1:waiting', '2:checking', '3:checking',
                        f'4:stop:{primary}', f'4:start:{backup}', '4:active_lans', '4:active',
                        '5:active_lans', '5:active',
                        f'6:stop:{backup}', '6:checking', f'6:start:{primary}',
                        f'6:stop:{primary}', f'6:start:{backup}', '6:active_lans', '6:active',
                        f'7:stop:{backup}', '7:checking', f'7:start:{primary}', *after, '7:waiting',
                    ]
                    if keep_xray:
                        expected[expected.index('5:active_lans'):] = [
                            '5:active_lans', f'5:start:{primary}', *(['5:active_lans'] * 44), f'5:stop:{primary}', '5:active_lans', '5:active',
                            '6:active_lans', f'6:start:{primary}', *(['6:active_lans'] * 44), f'6:stop:{primary}', '6:active_lans', '6:active',
                            '7:active_lans', f'7:start:{primary}', '7:primary_lans', f'7:stop:{backup}', '7:waiting',
                        ]
                    if manual:
                        expected = [
                            '1:primary_lans', '1:waiting', '2:stop:awgui0', '2:checking', '2:start:rwsubb0',
                            *[entry for cycle in range(2, 7) for entry in (f'{cycle}:active_lans', f'{cycle}:active')],
                            '7:active_lans', '7:start:awgui0', '7:primary_lans', '7:stop:rwsubb0', '7:waiting',
                        ]
                    self.assertEqual(result.stdout.splitlines(), expected)
                    for path in (Path(directory, 'net', primary), Path(directory, 'run')):
                        if path.name == 'run':
                            for file in path.iterdir():
                                file.unlink()
                        path.rmdir()
