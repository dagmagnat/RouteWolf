"""Exercise the installer preflight without touching host network or packages."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest


SOURCE = (Path(__file__).resolve().parents[1] / 'routewolf-install.sh').read_text(encoding='utf-8')


def function(name):
    start = SOURCE.index('\n' + name + '() {') + 1
    end = SOURCE.index('\n}', start) + 2
    return SOURCE[start:end]


def run(body, *names):
    definitions = '\n'.join(function(name) for name in names)
    return subprocess.run(['sh', '-s'], input=definitions + '\n' + body,
                          encoding='utf-8', capture_output=True, timeout=10)


class InstallerPreflightTests(unittest.TestCase):
    def test_opkg_dnsmasq_dependency_failure_preserves_working_resolver(self):
        result = run(r'''
routewolf_rd05_build() { return 1; }
routewolf_xwrt_base_ready() { return 1; }
pkg_is_installed() { return 1; }
detect_pkg_manager() { PKG_MANAGER=opkg; }
msgc() { :; }
opkg_package_command() { [ "$*" = "download dnsmasq-full" ]; }
quiet_cmd() {
    [ "$*" = "/tmp/routewolf-dnsmasq-preflight.log opkg --noaction install dnsmasq-full --cache /tmp/" ] || return 1
    echo simulated
}
grep() { [ "$2" = 'Collected errors:|Cannot satisfy|cannot find dependency' ]; }
pkg_remove() { echo "unexpected removal"; }
pkg_install() { echo "unexpected installation"; }
if dnsmasqfull; then exit 1; fi
''', 'dnsmasqfull')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, 'simulated\n')

    def test_rd03v2_repo_requires_the_tested_firmware_and_feed(self):
        repo = 'https://adcds.github.io/openwrt-xiaomi-ax3000t-rd03v2/v2/v2.1.4/packages.adb'
        helper = function('routewolf_rd03v2_repo')
        for path, name in (
            ('/etc/openwrt_release', 'openwrt_release'),
            ('/etc/rd03v2-release', 'rd03v2-release'),
            ('/tmp/sysinfo/board_name', 'board'),
            ('/etc/apk/repositories.d/distfeeds.list', 'feeds'),
        ):
            helper = helper.replace(path, f'"$TEST_ROOT/{name}"')
        fixture = {
            'openwrt_release': (
                "DISTRIB_REVISION='r0+38072-a673900609'\n"
                "DISTRIB_TARGET='qualcommax/ipq50xx'\n"
                "DISTRIB_ARCH='aarch64_cortex-a53'\n"
            ),
            'rd03v2-release': f"RD03V2_TAG='v2.1.4'\nRD03V2_REPO='{repo}'\n",
            'board': 'xiaomi,mi-router-ax3000t-v2\n',
            'feeds': repo + '\n',
        }
        cases = (
            (None, '', ''),
            ('openwrt_release', 'r0+38072-a673900609', 'r0+38073-other'),
            ('openwrt_release', 'qualcommax/ipq50xx', 'mediatek/filogic'),
            ('openwrt_release', 'aarch64_cortex-a53', 'aarch64_cortex-a7'),
            ('rd03v2-release', "TAG='v2.1.4'", "TAG='v2.1.3'"),
            ('rd03v2-release', repo, repo + '.other'),
            ('board', 'router-ax3000t-v2', 'router-ax3000t'),
            ('feeds', repo, '# ' + repo),
            ('kernel', '6.18.55', '6.18.56'),
        )
        for file, value, replacement in cases:
            with self.subTest(file=file, value=value), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                for name, contents in fixture.items():
                    (root / name).write_text(contents.replace(value, replacement) if name == file else contents)
                result = subprocess.run(
                    ['sh', '-s'],
                    input=helper + '\nuname() { echo "$TEST_KERNEL"; }\nroutewolf_rd03v2_repo\n',
                    env=dict(os.environ, TEST_ROOT=directory,
                             TEST_KERNEL=replacement if file == 'kernel' else '6.18.55'),
                    text=True, capture_output=True, timeout=10,
                )
                self.assertEqual(result.returncode == 0, file is None, result.stderr)
                self.assertEqual(result.stdout.strip(), repo if file is None else '')

    def test_rd03v2_standard_requires_exact_board_revision_and_abi(self):
        platform = Path(__file__).resolve().parents[1] / 'platforms/rd03v2-v1.14-standard'
        helper = (platform / 'install-deps.sh').read_text(encoding='utf-8')
        probe = helper[helper.index('kernel_version='):helper.index('\naction=')].replace(
            '/tmp/sysinfo/board_name', '"$TEST_ROOT/board"').replace(
            '/etc/openwrt_release', '"$TEST_ROOT/release"')
        abi = '6.12.94~22588d2e9f0a25da3a9864a6592f9e13-r1'
        release = ("DISTRIB_REVISION='r35297-25ee12629e'\n"
                   "DISTRIB_TARGET='qualcommax/ipq50xx'\n"
                   "DISTRIB_ARCH='aarch64_cortex-a53'\n")
        for bad in (None, 'board', 'revision', 'target', 'arch', 'kernel', 'abi'):
            with self.subTest(bad=bad), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                board = 'xiaomi,mi-router-ax3000t-v2' if bad != 'board' else 'xiaomi,mi-router-ax3000t'
                (root / 'board').write_text(board + '\n', newline='\n')
                original = {'revision': 'r35297-25ee12629e',
                            'target': 'qualcommax/ipq50xx', 'arch': 'aarch64_cortex-a53'}.get(bad)
                (root / 'release').write_text(release.replace(original, 'unmatched') if original else release,
                                              newline='\n')
                result = subprocess.run(
                    ['sh', '-s'], input=probe + """
uname() { printf '%s\\n' "$TEST_RELEASE"; }
apk() { printf 'kernel-%s aarch64_cortex-a53 [installed]\\n' "$TEST_ABI"; }
probe
""", text=True, capture_output=True, timeout=10,
                    env=dict(os.environ, TEST_ROOT=root.as_posix(),
                             TEST_RELEASE='6.12.94' if bad != 'kernel' else '6.18.55',
                             TEST_ABI=abi if bad != 'abi' else '6.12.94~other-r1'),
                )
                self.assertEqual(result.returncode == 0, bad is None, result.stderr)

    def test_snapshot_requires_exact_device_release_architecture_and_kernel(self):
        cases = (
            ('xiaomi,mi-router-4c', 'ramips/mt76x8', 'mipsel_24kc', 'eafa93300083631197429f2213697d5b'),
            ('xiaomi,miwifi-mini', 'ramips/mt7620', 'mipsel_24kc', 'e9fedb550049b909ee908c1cb2396775'),
            ('xiaomi,aiot-ac2350', 'ath79/generic', 'mips_24kc', '08472e4058c44b683bc720c4c463d58c'),
        )
        helper = function('routewolf_snapshot_root').replace('/tmp/sysinfo/board_name', '"$TEST_ROOT/board"').replace('/etc/openwrt_release', '"$TEST_ROOT/release"')
        fixture = r'''
opkg() {
    case "$1" in
        status) printf 'Version: %s\n' "$TEST_KERNEL" ;;
        print-architecture) printf 'arch %s 10\n' "$TEST_ARCH" ;;
    esac
}
uname() { printf '%s\n' "$TEST_UNAME"; }
routewolf_snapshot_root
'''
        for board, target, arch, abi in cases:
            for bad in ('none', 'board', 'release', 'target', 'arch', 'kernel', 'uname'):
                with self.subTest(board=board, bad=bad), tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    (root/'board').write_text(board if bad != 'board' else 'other,router')
                    (root/'release').write_text("DISTRIB_RELEASE='%s'\nDISTRIB_TARGET='%s'\n" % (
                        '23.05.6' if bad != 'release' else '24.10.8', target if bad != 'target' else 'ramips/mt7621'))
                    result = subprocess.run(['sh', '-s'], input=helper+'\n'+fixture, encoding='utf-8', capture_output=True,
                        env=dict(os.environ, TEST_ROOT=root.as_posix(),
                                 TEST_ARCH=arch if bad != 'arch' else 'aarch64_cortex-a53',
                                 TEST_KERNEL='5.15.189-1-'+abi if bad != 'kernel' else '5.15.189-1-custom',
                                 TEST_UNAME='5.15.189' if bad != 'uname' else '6.6.1'), timeout=10)
                    self.assertEqual(result.returncode == 0, bad == 'none', result.stderr)
                    if bad == 'none':
                        self.assertIn('raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6', result.stdout)

    def test_snapshot_rewrites_only_official_release_feeds_and_keeps_backup(self):
        original = ('src/gz core https://downloads.openwrt.org/releases/23.05.6/targets/ramips/mt76x8/packages\n'
                    'src/gz base https://archive.openwrt.org/releases/23.05.6/packages/mipsel_24kc/base\n'
                    'src/gz custom https://custom.example.org/releases/23.05.6/packages\n'
                    'src/gz other https://downloads.openwrt.org/releases/24.10.8/packages/mipsel_24kc/base\n')
        helper = function('routewolf_prepare_snapshot').replace('feed=/etc/opkg/distfeeds.conf', 'feed="$TEST_ROOT/distfeeds.conf"')
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'distfeeds.conf').write_text(original)
            result = subprocess.run(['sh', '-s'], input=helper+r'''
routewolf_snapshot_root() { echo https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6; }
msg() { :; }
routewolf_prepare_snapshot && routewolf_prepare_snapshot
''', encoding='utf-8', capture_output=True, env=dict(os.environ, TEST_ROOT=root.as_posix()), timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            text = (root/'distfeeds.conf').read_text()
            self.assertEqual(text.count('raw.githubusercontent.com'), 2)
            self.assertIn('https://custom.example.org/releases/23.05.6/packages', text)
            self.assertIn('/releases/24.10.8/', text)
            self.assertEqual((root/'distfeeds.conf.before-routewolf-snapshot').read_text(), original)

    def test_opkg_mirrors_preserve_release_and_restore_on_failure(self):
        original = (
            '# configured feeds\n'
            'src/gz base https://downloads.openwrt.org/releases/23.05.6/packages/mipsel_24kc/base\n'
            'src/gz kernel https://downloads.openwrt.org/releases/23.05.6/targets/ramips/mt76x8/kmods/5.15.189-1-eafa93300083631197429f2213697d5b\n'
            'src/gz custom https://packages.example.org/custom\n'
            'src/gz snapshot https://downloads.openwrt.org/snapshots/targets/ramips/mt76x8/packages\n'
        )
        helper = function('opkg_update_with_mirrors').replace(
            'feed=/etc/opkg/distfeeds.conf', 'feed="$TEST_ROOT/distfeeds.conf"').replace(
            '/tmp/routewolf-pkg-update.log', '"$TEST_ROOT/update.log"').replace(
            '/tmp/routewolf-opkg-mirror.XXXXXX', '"$TEST_ROOT/work.XXXXXX"')
        fixture = r'''
msg() { :; }
routewolf_prepare_snapshot() { :; }
routewolf_finish_snapshot() { :; }
quiet_cmd() {
    url=$(awk '$2=="base" {print $3}' "$TEST_ROOT/distfeeds.conf")
    printf '%s\n' "$url" >> "$TEST_ROOT/attempts"
    printf 'Signature check passed.\n' > "$1"
    case "$url" in *"$WIN_HOST"/*) [ "$WIN_HOST" != none ] ;; *) return 1 ;; esac
}
opkg_update_with_mirrors
'''
        for host, attempts, success in (
            ('downloads.openwrt.org', 2, True),
            ('archive.openwrt.org', 1, True),
            ('mirror-03.infra.openwrt.org', 3, True),
            ('none', 3, False),
        ):
            with self.subTest(host=host), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                feed = root/'distfeeds.conf'
                feed.write_text(original, encoding='utf-8', newline='\n')
                result = subprocess.run(
                    ['sh', '-s'], input=helper+'\n'+fixture, text=True,
                    capture_output=True, timeout=10,
                    env=dict(os.environ, TEST_ROOT=root.as_posix(), WIN_HOST=host))
                self.assertEqual(result.returncode == 0, success, result.stderr)
                self.assertEqual(len((root/'attempts').read_text().splitlines()), attempts)
                expected = original
                if success and host != 'downloads.openwrt.org':
                    expected = original.replace('https://downloads.openwrt.org/releases/',
                                                'https://'+host+'/releases/')
                    self.assertEqual((root/'distfeeds.conf.before-routewolf-mirror').read_text(), original)
                self.assertEqual(feed.read_text(), expected)
                self.assertEqual(list(root.glob('work.*')), [])

    def test_snapshot_commands_restore_complete_archive_feeds_even_on_failure(self):
        original = 'src/gz base https://archive.openwrt.org/releases/23.05.6/packages/mipsel_24kc/base\n'
        helpers = '\n'.join(function(name) for name in (
            'routewolf_prepare_snapshot', 'routewolf_finish_snapshot',
            'opkg_update_with_mirrors', 'opkg_package_command'))
        helpers = helpers.replace('feed=/etc/opkg/distfeeds.conf', 'feed="$TEST_ROOT/distfeeds.conf"')
        fixture = r'''
routewolf_snapshot_root() { echo https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6; }
msg() { :; }
quiet_cmd() {
    grep 'raw.githubusercontent.com' "$TEST_ROOT/distfeeds.conf" >> "$TEST_ROOT/attempts"
    return "$TEST_RESULT"
}
ROUTEWOLF_OPKG_PARTIAL=0
case "$TEST_ACTION" in update) opkg_update_with_mirrors ;; install) opkg_package_command install dnsmasq-full ;; esac
'''
        for action, result in (('update', '0'), ('update', '1'), ('install', '0'), ('install', '1')):
            with self.subTest(action=action, result=result), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root/'distfeeds.conf').write_text(original)
                completed = subprocess.run(['sh', '-s'], input=helpers+'\n'+fixture,
                    encoding='utf-8', capture_output=True, timeout=10,
                    env=dict(os.environ, TEST_ROOT=root.as_posix(), TEST_ACTION=action, TEST_RESULT=result))
                self.assertEqual(completed.returncode == 0, result == '0', completed.stderr)
                self.assertIn('raw.githubusercontent.com', (root/'attempts').read_text())
                self.assertEqual((root/'distfeeds.conf').read_text(), original)

    def test_generic_releases_select_archive_and_recover_without_error_output(self):
        helper = function('opkg_update_with_mirrors').replace(
            'feed=/etc/opkg/distfeeds.conf', 'feed="$TEST_ROOT/distfeeds.conf"').replace(
            '/tmp/routewolf-pkg-update.log', '"$TEST_ROOT/update.log"')
        fixture = r'''
routewolf_prepare_snapshot() { :; }
routewolf_finish_snapshot() { :; }
msg() { printf '%s\n' "$1"; }
quiet_cmd() {
    url=$(awk '$2=="core" {print $3}' "$TEST_ROOT/distfeeds.conf")
    printf '%s\n' "$url" >> "$TEST_ROOT/attempts"
    if [ "$TEST_MODE" = fallback ] && [ "$(wc -l < "$TEST_ROOT/attempts")" -eq 1 ]; then
        echo 'ERROR: failed initial source'; echo 'download failed' > "$1"; return 1
    fi
    echo 'Signature check passed.' > "$1"
}
opkg_update_with_mirrors
'''
        for release in ('23.05.0', '23.05.5', '23.05.6', '24.10.8', '26.12.1'):
            for mode in ('ready', 'fallback'):
                with self.subTest(release=release, mode=mode), tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    suffix = '/releases/'+release+'/targets/ipq40xx/generic/packages'
                    (root/'distfeeds.conf').write_text('src/gz core https://downloads.openwrt.org'+suffix+'\n')
                    result = subprocess.run(['sh', '-s'], input=helper+'\n'+fixture,
                        encoding='utf-8', capture_output=True, timeout=10,
                        env=dict(os.environ, TEST_ROOT=root.as_posix(), TEST_MODE=mode))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    attempts = (root/'attempts').read_text().splitlines()
                    first_host = 'archive.openwrt.org' if release.startswith('23.05.') else 'downloads.openwrt.org'
                    self.assertEqual(attempts[0], 'https://'+first_host+suffix)
                    self.assertEqual(len(attempts), 1 if mode == 'ready' else 2)
                    self.assertNotIn('ERROR', result.stdout+result.stderr)
                    self.assertTrue(all(url.endswith(suffix) for url in attempts))

    def test_luci_restarts_network_only_for_unloaded_protocol(self):
        dependencies = (Path(__file__).resolve().parents[1] /
                        'luci-app-routewolf/root/usr/libexec/routewolf-ui/dependencies.sh')
        definitions = dependencies.read_text(encoding='utf-8').replace(
            '/etc/init.d/network restart >/dev/null 2>&1', 'restart_network')
        behavior = r'''
phase() { printf '%s\n' "$1"; }
reason() { :; }
sleep() { :; }
network_protocol_loaded() { [ "$1" = openvpn ] || [ "$loaded" = yes ]; }
network_routing_ready() { return 0; }
restart_network() { echo restart; loaded=$after_restart; }

loaded=no; after_restart=yes
load_network_protocol openvpn || exit 1
load_network_protocol wireguard || exit 2
load_network_protocol wireguard || exit 3
loaded=no; after_restart=no
if load_network_protocol amneziawg; then exit 4; fi
'''
        result = subprocess.run(['sh', '-s'], input=definitions + '\n' + behavior,
                                encoding='utf-8', capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['network-restart', 'restart',
                                                      'network-restart', 'restart'])

    def test_protocol_restart_waits_for_lan_and_wan_routes(self):
        dependencies = (Path(__file__).resolve().parents[1] /
                        'luci-app-routewolf/root/usr/libexec/routewolf-ui/dependencies.sh')
        definitions = dependencies.read_text(encoding='utf-8').replace(
            '/etc/init.d/network restart >/dev/null 2>&1', 'restart_network')
        fixture = r'''
phase() { :; }
reason() { echo "reason=$1"; }
sleep() { ticks=$((ticks+1)); }
network_protocol_loaded() { [ "$loaded" = yes ]; }
network_routing_ready() { [ "$ticks" -ge "$ready_after" ]; }
restart_network() { loaded=yes; ticks=0; }
loaded=no; ready_after=2
load_network_protocol amneziawg || exit 1
echo "ready_at=$ticks"
loaded=no; ready_after=99
if load_network_protocol amneziawg; then exit 2; fi
echo "timeout_at=$ticks"
'''
        result = subprocess.run(['sh', '-s'], input=definitions+'\n'+fixture,
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('ready_at=2', result.stdout)
        self.assertIn('reason=network-not-ready', result.stdout)
        self.assertIn('timeout_at=45', result.stdout)

    def test_removes_named_and_anonymous_legacy_domain_sets(self):
        result = run(r'''
uci() {
    case "$*" in
        '-X show firewall') cat <<'UCI'
firewall.routewolf_domains=ipset
firewall.routewolf_domains.name='vpn_domains'
firewall.cfg156e2a=ipset
firewall.cfg156e2a.name='vpn_domains'
firewall.rule=rule
firewall.rule.name='vpn_domains'
firewall.other=ipset
firewall.other.name='other'
UCI
        ;;
        '-q delete '*) printf '%s\n' "$3" ;;
        *) return 1 ;;
    esac
}
delete_uci_sections_by_name firewall ipset vpn_domains
''', 'uci_sections_by_option', 'delete_uci_sections_by_name')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['firewall.routewolf_domains', 'firewall.cfg156e2a'])

    def test_picks_package_manager_by_firmware_even_with_both_installed(self):
        result = run(r'''
apk() { :; }
opkg() { :; }
for version in 23 24 25 26; do
    VERSION_ID=$version
    detect_pkg_manager || exit 1
    echo "$PKG_MANAGER"
done
''', 'detect_pkg_manager')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split(), ['opkg', 'opkg', 'apk', 'apk'])

    def test_xwrt_26_uses_its_only_installed_manager(self):
        for available, expected in (('opkg', 'opkg'), ('apk', 'apk')):
            result = run("""
VERSION_ID=26
command() { [ "$1" = -v ] && [ "$2" = '"""+available+"""' ]; }
msgc() { :; }
detect_pkg_manager && echo "$PKG_MANAGER"
""", 'detect_pkg_manager')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), expected)

    def test_custom_build_ids_require_exact_external_awg_packages(self):
        result = run(r"""
routewolf_rd03v2_repo() { [ "${rd03v2:-0}" = 1 ]; }
ROUTEWOLF_AWG_IPK_DIR=
if awg_external_build_required 24.10.8; then exit 1; fi
if awg_external_build_required 25.12.6; then exit 2; fi
awg_external_build_required 26.04_b202602280042 || exit 3
awg_external_build_required SNAPSHOT || exit 4
rd03v2=1
if awg_external_build_required SNAPSHOT; then exit 6; fi
ROUTEWOLF_AWG_IPK_DIR=/verified/local/packages
if awg_external_build_required 26.04_b202602280042; then exit 5; fi
""", 'awg_external_build_required')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_partial_signed_opkg_updates_continue(self):
        result = run(r'''
prepare_install_storage() { :; }
pkg_update() { return 1; }
grep() { [ "$*" = '-Fq Signature check passed. /tmp/routewolf-pkg-update.log' ] && [ "$signed" = yes ]; }
msgc() { printf '%s\n' "$2"; }
PKG_MANAGER=opkg; signed=yes
check_repo && [ "$ROUTEWOLF_OPKG_PARTIAL" = 1 ] || exit 1
signed=no
if check_repo; then exit 2; fi
PKG_MANAGER=apk; signed=yes
if check_repo; then exit 3; fi
''', 'check_repo')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('verified indexes', result.stdout)
        self.assertIn('retry opkg update', result.stdout)
        self.assertIn('configured APK repositories', result.stdout)
        self.assertNotIn('25.12', result.stdout)

    def test_missing_package_retries_after_partial_refresh(self):
        result = run(r'''
ROUTEWOLF_OPKG_PARTIAL=1
routewolf_prepare_snapshot() { :; }
routewolf_finish_snapshot() { :; }
quiet_cmd() { shift; printf '%s\n' "$*"; [ "$retried" = yes ]; }
pkg_update() { retried=yes; echo 'refresh'; return 1; }
msg() { :; }
opkg_package_command install wireguard-tools kmod-wireguard
''', 'opkg_package_command')
        self.assertEqual(result.returncode, 0, result.stderr)
        install = 'opkg install wireguard-tools kmod-wireguard'
        self.assertEqual(result.stdout.splitlines(), [install, 'refresh', install])

    def test_heavy_backends_require_64_mib_of_actual_ram(self):
        result = run(r'''
awk() { printf 'MemTotal: %s kB\n' "$ram" | command awk "$1"; }
msgc() { :; }
ram=58260
if require_proxy_ram; then exit 1; fi
ram=65535
if require_proxy_ram; then exit 2; fi
ram=65536
require_proxy_ram || exit 3
ram=244000
require_proxy_ram
''', 'routewolf_proxy_ram_sufficient', 'require_proxy_ram')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_apk_dnsmasq_install_skips_low_memory_and_never_removes_on_failure(self):
        result = run(r'''
awk() { printf '%s\n' "$ram"; }
msgc() { printf '%s\n' "$2"; }
routewolf_rd03v2_repo() { return 1; }
pkg_install() { printf 'install %s\n' "$*"; return 137; }
pkg_remove() { echo unexpected-removal; exit 99; }
ram=8191
if install_dnsmasq_full_apk; then exit 1; fi
ram=10240
install_dnsmasq_full_apk
[ "$?" -eq 137 ]
''', 'install_dnsmasq_full_apk')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('install dnsmasq-full\n'), 1)
        self.assertIn('Less than 8 MiB', result.stdout)
        self.assertIn('APK was killed', result.stdout)
        self.assertNotIn('unexpected-removal', result.stdout)

    def test_rd03v2_dnsmasq_replaces_a_pin_after_downloading_packages(self):
        result = run(r'''
awk() { echo 32768; }
msgc() { :; }
routewolf_rd03v2_repo() { [ "$board" = rd03v2 ]; }
grep() { [ "$*" = "-q ^dnsmasq= /etc/apk/world" ] && [ "$pin" = yes ]; }
pkg_install() { printf '%s\n' "$*"; }
board=rd03v2 pin=yes
install_dnsmasq_full_apk || exit 1
pin=no
install_dnsmasq_full_apk || exit 2
board=other pin=yes
install_dnsmasq_full_apk
''', 'install_dnsmasq_full_apk')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            '--cache-packages --cache-predownload dnsmasq dnsmasq-full',
            'dnsmasq-full',
            'dnsmasq-full',
        ])


if __name__ == '__main__':
    unittest.main()
