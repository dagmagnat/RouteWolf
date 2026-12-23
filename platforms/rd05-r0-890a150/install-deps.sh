#!/bin/sh
set -eu

case "${1:-}" in
    dns|awg) component=$1 ;;
    *) exit 2 ;;
esac
assets=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$2"

[ "$(cat /tmp/sysinfo/board_name)" = xiaomi,r4-rd05 ]
grep -Fxq "DISTRIB_REVISION='r0-890a150'" /etc/openwrt_release
[ "$(opkg status kernel | sed -n 's/^Version: //p')" = '6.6.114~655b45e08d2b8e0a6ef18fdd2c9c495a-r1' ]
sha256sum -c "$assets/$component.sha256"

opkg_preflight() {
    if ! opkg --noaction install "$@" > preflight.log 2>&1 ||
        grep -Eq 'Collected errors:|Cannot satisfy|cannot find dependency' preflight.log; then
        cat preflight.log >&2
        return 1
    fi
}

if [ "$component" = awg ]; then
    opkg_preflight ./*.ipk
    opkg install ./*.ipk
    amneziawg-go --version | grep -q '^amneziawg-go v3\.1\.'
    awg --version | grep -q '^amneziawg-tools v3\.1\.'
    [ -c /dev/net/tun ] && [ -f /lib/netifd/proto/amneziawg.sh ]
    exit
fi

package=./dnsmasq_2.93-r1.1_mipsel_24kc.ipk
stock=./dnsmasq_2.93-r1_mipsel_24kc.ipk
[ -z "$(uci changes dhcp)" ]
opkg_preflight "$package"

cp -p /etc/config/dhcp dhcp.before
if [ -f /etc/dnsmasq.conf ]; then
    cp -p /etc/dnsmasq.conf dnsmasq.conf.before
fi

restore_config() {
    if ! cmp -s dhcp.before /etc/config/dhcp; then
        cp -p dhcp.before /etc/config/dhcp || return 1
    fi
    if [ -f dnsmasq.conf.before ] && ! cmp -s dnsmasq.conf.before /etc/dnsmasq.conf; then
        cp -p dnsmasq.conf.before /etc/dnsmasq.conf || return 1
    fi
}

dns_ready() {
    dnsmasq --version | grep -Eq '(^|[[:space:]])nftset([[:space:]]|$)' &&
        dnsmasq --test && /etc/init.d/dnsmasq restart && /etc/init.d/dnsmasq running
}

if opkg install "$package" && restore_config && dns_ready; then
    exit 0
fi

echo 'RD05: restoring the stock DNS package after the upgrade failed.' >&2
if ! opkg --force-downgrade install "$stock" || ! restore_config ||
    ! /etc/init.d/dnsmasq restart || ! /etc/init.d/dnsmasq running; then
    echo 'RD05: DNS recovery failed. See the opkg output above.' >&2
fi
exit 1
