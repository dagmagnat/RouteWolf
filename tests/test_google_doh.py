from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT/'runtime/routewolf-doh.sh').read_text(encoding='utf8')
INSTALL = (ROOT/'routewolf-install.sh').read_text(encoding='utf8')


class GoogleDoH(unittest.TestCase):
    def shell(self, script):
        with tempfile.TemporaryDirectory() as d:
            result = subprocess.run(['sh','-eu'],input=script,cwd=d,encoding='utf8',
                                    capture_output=True,timeout=25)
            self.assertEqual(result.returncode,0,result.stderr)
            return result.stdout.strip()

    def test_explicit_opt_in(self):
        ask = INSTALL[INSTALL.index('doh_question()'):INSTALL.index('install_google_doh()')]
        ask = ask.replace('[ -t 0 ]','true').replace('/etc/', './etc/')
        self.shell(ask+"""
for expected in yes yes no no no; do
    doh_question
    test "$want_doh" = "$expected"
done <<EOF
Да
yes
n

other
EOF
""")

    def test_rules_and_outage(self):
        funcs = SCRIPT.split('\ncase "$1" in')[0].replace('dir=/tmp/dnsmasq.d','dir=.')
        self.shell(funcs+"""
eligible() { return 0; }
healthy() { return 0; }
dnsmasq() { return 0; }
reload_dns() { echo reload >> calls; }
cat > domains.lst <<EOF
nftset=/stream.test/4#inet#fw4#vpn_domains
nftset=/iptv.stream.test/4#inet#fw4#vpn_domains
EOF
cat > routewolf-ui.conf <<EOF
nftset=/iptv.stream.test/4#inet#fw4#rwui_e4
nftset=/own.test/4#inet#fw4#rwui_d4
EOF
sync_dns
sync_dns
test "$(wc -l < calls)" -eq 1
grep -qxF 'server=/stream.test/127.0.0.1#5054' "$servers"
grep -qxF 'server=/own.test/127.0.0.1#5054' "$servers"
grep -qxF 'server=/iptv.stream.test/#' "$servers"
healthy() { return 1; }
sync_dns
test ! -s "$servers"
echo keep > "$servers"
sync_dns
grep -qx keep "$servers"
""")

    def test_profile_precedence(self):
        funcs = SCRIPT.split('\ncase "$1" in')[0].replace('/var/run/routewolf-ui-backup/status','status').replace('state=/etc/routewolf-ui','state=.')
        self.shell(funcs+"""
uci() {
    case "$3" in
        *.active_profile) echo primary ;;
        *.active_mode|*.routing) echo routewolf ;;
        *.backup_profile) echo backup ;;
        *.primary.dns) echo 10.77.0.1 ;;
    esac
}
if eligible; then exit 1; fi
echo active >status
eligible
echo wan >status
if eligible; then exit 1; fi
""")

    def test_console_interface_dns(self):
        funcs = SCRIPT.split('\ncase "$1" in')[0].replace('/var/run/routewolf-ui-backup/status','status').replace('state=/etc/routewolf-ui','state=.').replace('/etc/routewolf/route.conf','route.conf')
        self.shell(funcs+"""
uci() {
    case "$3" in
        network.awg0.dns) echo 10.77.0.1 ;;
    esac
}
echo "VPN_ROUTE_DEV='awg0'" >route.conf
if eligible; then exit 1; fi
echo "VPN_ROUTE_DEV='wg0'" >route.conf
eligible
touch paused-route.conf
if eligible; then exit 1; fi
""")

    def test_packages(self):
        fn=INSTALL[INSTALL.index('install_google_doh()'):INSTALL.index('finish_doh()')]
        fn=fn.replace('/etc/','./etc/').replace('/www/','./www/').replace('/proc/net/','./proc/')
        self.shell(fn+r"""
SCRIPT_DIR=.
mkdir -p etc/init.d etc/config etc/routewolf runtime www/luci-static
printf '#!/bin/sh\nexit 0\n' >runtime/routewolf-doh.sh
echo 'exit 0' >etc/rc.common
timeout() { :; }
nslookup() { :; }
uci() {
    case "$3" in
        *.confdir) echo /tmp/dnsmasq.d ;;
        *.force_dns) echo 0 ;;
        *.dnsmasq_config_update) echo - ;;
        *.resolver_url) echo https://dns.google/dns-query ;;
    esac
}
pkg_is_installed() { return 0; }
pkg_install() {
    echo "$*" >> installed
    grep -q 'https://dns.google/dns-query' etc/config/https-dns-proxy || return 1
    printf '#!/bin/sh\nexit 0\n' >etc/init.d/https-dns-proxy
    chmod +x etc/init.d/https-dns-proxy
}
install_google_doh
grep -qx luci-i18n-https-dns-proxy-ru installed
grep -qx luci-app-https-dns-proxy installed
if install_google_doh; then exit 1; fi
""")
