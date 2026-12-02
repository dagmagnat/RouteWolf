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
[ "$(uname -r)" = "$BUILD_KERNEL_RELEASE" ] && \
{ [ -z "$kernel" ] || [ "$kernel" = "$BUILD_KERNEL" ]; } || {
    echo "Incompatible firmware: $distribution $release $board $kernel" >&2
    echo "Required: X-WRT $BUILD_RELEASE xiaomi,miwifi-r3 $BUILD_KERNEL" >&2
    exit 1
}
(cd "$dir" && sha256sum -c SHA256SUMS)
# This X-Wrt image strips OPKG records and defaults force_depends=1 upstream.
# Verify the actual original modules independently of its dependency resolver.
(cd / && sha256sum -c "$dir/firmware-modules.sha256")
echo 'Firmware, module fingerprints, kernel release and package checksums match.'
[ "${1:---check}" = --install ] || exit 0
opkg install "$dir/$BUILD_MODULE" "$dir/$BUILD_TOOLS"
modprobe amneziawg
awg --version
echo 'Packages installed. Network profiles and routes have not been changed.'
