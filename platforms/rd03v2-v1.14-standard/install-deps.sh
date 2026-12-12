#!/bin/sh
# Install the pinned ADCDS modules and stable OpenWrt DNS packages as one APK transaction.
set -eu

assets=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
kernel_version='6.12.94~22588d2e9f0a25da3a9864a6592f9e13-r1'

probe() {
    [ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = xiaomi,mi-router-ax3000t-v2 ] &&
        [ "$(uname -r)" = 6.12.94 ] &&
        grep -Fxq "DISTRIB_REVISION='r35297-25ee12629e'" /etc/openwrt_release &&
        grep -Fxq "DISTRIB_TARGET='qualcommax/ipq50xx'" /etc/openwrt_release &&
        grep -Fxq "DISTRIB_ARCH='aarch64_cortex-a53'" /etc/openwrt_release &&
        apk list --installed kernel 2>/dev/null |
            awk -v expected="kernel-$kernel_version" '$1 == expected { found=1 } END { exit !found }'
}

action=${1:-check}
case "$action" in
    probe) probe; exit "$?" ;;
    check|install) ;;
    *) echo "Usage: $0 [probe|check|install]" >&2; exit 2 ;;
esac
probe || { echo 'This kit requires Xiaomi RD03v2 on ADCDS v1.14 Standard (exact kernel ABI).' >&2; exit 1; }
[ -r "$assets/openwrt/packages.adb" ] || {
    echo 'Установите пакеты RD03v2 из полного архива RouteWolf. Use the complete RouteWolf installer for RD03v2 packages.' >&2
    exit 1
}
(
    cd "$assets"
    sha256sum -c SHA256SUMS >/dev/null
)

# Limit the release key to this transaction; do not modify system trust or feeds.
key_dir=$(mktemp -d /tmp/routewolf-rd03v2-keys.XXXXXX)
trap 'rm -rf "$key_dir"' EXIT
trap 'exit 1' HUP INT TERM
cp /etc/apk/keys/*.pem "$key_dir/"
cp "$assets/openwrt-25.12.pem" "$key_dir/"

apk_local() {
    apk --keys-dir "$key_dir" --repositories-file /dev/null \
        --repository "$assets/openwrt/packages.adb" --no-network "$@"
}

set -- 'dnsmasq-full=2.93-r4' 'ip-tiny=6.18.0-r2'
while IFS= read -r pkg; do
    set -- "$@" "$assets/$pkg"
done < "$assets/adcds-packages.list"

apk_local add --simulate "$@"
[ "$action" = install ] || exit 0
apk_local add "$@"
dnsmasq --version | grep -Eq '(^|[[:space:]])nftset([[:space:]]|$)'
dnsmasq --test
awg --version
[ -r /lib/netifd/proto/amneziawg.sh ] || [ -r /lib/netifd/proto/awg.sh ]
