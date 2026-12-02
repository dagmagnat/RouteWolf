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
# Restore only the six proven built-in components whose metadata CLEAN_IPKG removed.
# No firmware files are replaced; keep the original status before appending records.
inventory=/usr/lib/opkg/status
backup=/etc/routewolf/xwrt-opkg-status.before-awg
mkdir -p /etc/routewolf
[ -e "$backup" ] || cp "$inventory" "$backup"
for component in kernel libc kmod-udptunnel4 kmod-udptunnel6 kmod-crypto-lib-chacha20poly1305 kmod-crypto-lib-curve25519; do
    if ! opkg status "$component" | grep -q '^Status: .* installed$'; then
        printf '\n' >> "$inventory"
        awk -v package="$component" 'BEGIN {RS=""; ORS="\n\n"} $1=="Package:" && $2==package {print}' \
            "$dir/firmware-inventory" >> "$inventory"
    fi
    list="/usr/lib/opkg/info/$component.list"
    if [ ! -e "$list" ]; then
        case "$component" in
            kernel) : > "$list" ;;
            libc) printf '/lib/libc.so\n' > "$list" ;;
            kmod-udptunnel4) printf '/lib/modules/%s/udp_tunnel.ko\n' "$BUILD_KERNEL_RELEASE" > "$list" ;;
            kmod-udptunnel6) printf '/lib/modules/%s/ip6_udp_tunnel.ko\n' "$BUILD_KERNEL_RELEASE" > "$list" ;;
            kmod-crypto-lib-chacha20poly1305) printf '/lib/modules/%s/libchacha20poly1305.ko\n' "$BUILD_KERNEL_RELEASE" > "$list" ;;
            kmod-crypto-lib-curve25519) printf '/lib/modules/%s/libcurve25519.ko\n' "$BUILD_KERNEL_RELEASE" > "$list" ;;
        esac
    fi
done
scratch=$(mktemp -d /tmp/routewolf-awg-local.XXXXXX)
trap 'rm -f "$scratch/opkg.conf"; rmdir "$scratch/lists" "$scratch" 2>/dev/null || true' EXIT HUP INT TERM
mkdir "$scratch/lists"
cat > "$scratch/opkg.conf" <<EOF
dest root /
dest ram /tmp
lists_dir ext $scratch/lists
option overlay_root /overlay
arch all 1
arch noarch 1
arch mipsel_24kc 10
EOF
# Empty indexes prevent fetching unrelated packages from OpenWrt feeds.
opkg -f "$scratch/opkg.conf" install "$dir/$BUILD_MODULE" "$dir/$BUILD_TOOLS"
modprobe amneziawg
awg --version
echo 'Packages installed. Network profiles and routes have not been changed.'
