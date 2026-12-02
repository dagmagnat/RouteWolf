#!/bin/sh
# Install a locally transferred, verified build only on its exact firmware.
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "${1:---check}" in --check|--install) ;; *) echo 'Usage: install-local.sh [--check|--install]' >&2; exit 2 ;; esac
[ "$(id -u)" = 0 ] || { echo 'Run as root.' >&2; exit 1; }
command -v opkg >/dev/null || { echo 'This build requires OPKG.' >&2; exit 1; }
[ -r "$dir/build.env" ] || { echo 'Missing build metadata.' >&2; exit 1; }
. "$dir/build.env"
distribution=$(sed -n "s/^DISTRIB_ID='\([^']*\)'/\1/p" /etc/openwrt_release)
release=$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'/\1/p" /etc/openwrt_release)
target=$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'/\1/p" /etc/openwrt_release)
board=$(cat /tmp/sysinfo/board_name)
kernel=$(opkg status kernel | sed -n 's/^Version: //p')
[ "$distribution" = X-WRT ] && [ "$release" = "$BUILD_RELEASE" ] && \
[ "$target" = ramips/mt7620 ] && [ "$board" = xiaomi,miwifi-r3 ] && \
[ "$kernel" = "$BUILD_KERNEL" ] || {
    echo "Incompatible firmware: $distribution $release $board $kernel" >&2
    echo "Required: X-WRT $BUILD_RELEASE xiaomi,miwifi-r3 $BUILD_KERNEL" >&2
    exit 1
}
(cd "$dir" && sha256sum -c SHA256SUMS)
# Refuse missing kernel dependencies before OPKG can fetch a module from other feeds.
for dependency in kmod-udptunnel4 kmod-udptunnel6 kmod-crypto-lib-chacha20poly1305 kmod-crypto-lib-curve25519; do
    opkg status "$dependency" | grep -q '^Status: .* installed$' || {
        echo "Missing matching kernel dependency: $dependency. Do not fetch a different kernel build." >&2
        exit 1
    }
done
echo 'Firmware, kernel ABI, checksums and installed kernel dependencies match.'
[ "${1:---check}" = --install ] || exit 0
opkg install "$dir/$BUILD_MODULE" "$dir/$BUILD_TOOLS"
modprobe amneziawg
awg --version
echo 'Packages installed. Network profiles and routes have not been changed.'
