#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
port="$repo/tools/mi-router-r3"
work=${1:?Usage: build.sh ABSOLUTE_NEW_BUILD_DIRECTORY [24.10.8|25.12.6]}
[[ "$work" = /* && ! -e "$work" ]] || { echo 'Supply an absolute, new build directory.' >&2; exit 1; }
version=${2:-23.05.6}
case "$version" in
    23.05.6) commit=761ee326d7e0c9be4569ec1428816c008a202757; kernel=5.15.189 ;;
    24.10.8) commit=0b795ce79e23b553aa184080c390f9ce92a2b6d4; kernel=6.6.144; port="$port/$version" ;;
    25.12.6) commit=64900e756efa667774214f9c6b17c113222e01f7; kernel=6.12.112; port="$port/$version" ;;
    *) echo "Unsupported OpenWrt version $version" >&2; exit 1 ;;
esac
mkdir -p "$work/output"
exec > >(tee "$work/output/build.log") 2>&1

# Match the published release and use the exact feed commits it pins.
git clone --depth 1 --branch "v$version" https://github.com/openwrt/openwrt.git "$work/source"
cd "$work/source"
test "$(git rev-parse HEAD)" = "$commit"
git apply --check "$port/board.patch"
git apply "$port/board.patch"
# The package metadata pass can run before the MIPS kernel config is visible.
# Retain the optimized implementations that the final kmod recipes package.
cat >> target/linux/ramips/mt7620/config-${kernel%.*} <<'KCONFIG'
CONFIG_CRYPTO_CHACHA_MIPS=m
CONFIG_CRYPTO_POLY1305_MIPS=m
KCONFIG
sed -e 's@https://git.openwrt.org/feed/@https://github.com/openwrt/@g' \
    -e 's@https://git.openwrt.org/project/luci.git@https://github.com/openwrt/luci.git@g' \
    feeds.conf.default > feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a
cp -a "$repo/tools/xwrt/packages" package/routewolf-awg
sed -i 's/for the exact X-Wrt SDK kernel/for the Xiaomi R3 OpenWrt kernel/' package/routewolf-awg/kmod-amneziawg/Makefile
# Use the LuCI implementation that matches our pinned netifd AWG helper.
awg_luci_commit=b757104ca63c04c9d11bf95dcaae42523cbf8552
awg_luci_archive="$work/awg-openwrt-$awg_luci_commit.tar.gz"
wget -qO "$awg_luci_archive" "https://codeload.github.com/2Grey/awg-openwrt/tar.gz/$awg_luci_commit"
printf '%s  %s\n' 9b6b04fcdac7375997bc244cd889bffe5ea2dbaecc9f1756a587778d849879b7 "$awg_luci_archive" | sha256sum -c -
tar -xzf "$awg_luci_archive" -C package/routewolf-awg --strip-components=1 \
    "awg-openwrt-$awg_luci_commit/luci-proto-amneziawg"
# The feed's older Xray cannot parse RouteWolf's TUN inbound.
rm -f package/feeds/packages/xray-core
cp -a "$repo/tools/mi-router-r3/xray-core" package/routewolf-xray
cp "$port/seed.config" .config
# WireGuard, built as an optional IPK, selects the hidden NET_UDP_TUNNEL
# symbol. The installed AWG package then pulls in the two UDP tunnel IPKs.
if [[ -n "${CCACHE_DIR:-}" ]]; then
    printf 'CONFIG_CCACHE_DIR="%s"\n' "$CCACHE_DIR" >> .config
fi
make defconfig
if [[ "$version" != 23.05.6 ]]; then
    for pkg in sing-box jq kmod-nft-tproxy coreutils-base64 bind-dig; do
        grep -Fxq "CONFIG_PACKAGE_$pkg=y" .config || { echo "Missing Podkop dependency $pkg" >&2; exit 1; }
    done
fi
grep -Fxq 'CONFIG_PACKAGE_kmod-wireguard=m' .config
package_manager=opkg
package_extension=ipk
if [[ "$version" = 25.12.6 ]]; then
    package_manager=apk-mbedtls
    package_extension=apk
fi
for option in CONFIG_TARGET_ramips_mt7620_DEVICE_xiaomi_miwifi-r3 CONFIG_PACKAGE_kmod-rt2800-soc \
    CONFIG_PACKAGE_kmod-mt76x2 CONFIG_PACKAGE_kmod-amneziawg CONFIG_PACKAGE_amneziawg-tools \
    CONFIG_PACKAGE_luci-proto-amneziawg CONFIG_PACKAGE_kmod-tun CONFIG_PACKAGE_curl \
    CONFIG_PACKAGE_xray-core CONFIG_PACKAGE_dnsmasq_full_nftset CONFIG_PACKAGE_luci-ssl "CONFIG_PACKAGE_$package_manager"; do
    grep -Fxq "$option=y" .config || { echo "Missing required option $option" >&2; exit 1; }
done
make -j"$(nproc)" download
if ! make -j"$(nproc)" V=s > "$work/full-build.log" 2>&1; then
    grep -E 'error:|Error [0-9]|ERROR:|failed to build' "$work/full-build.log" | tail -n 30 || :
    tail -n 65 "$work/full-build.log"
    cp build_dir/target-*/linux-ramips_mt7620/"linux-$kernel"/.config "$work/output/kernel.config" || :
    cp "$work/full-build.log" "$work/output/full-build.log"
    exit 1
fi
target=bin/targets/ramips/mt7620
mkdir -p "$work/output/unverified"
cp "$target/"*xiaomi_miwifi-r3* "$work/output/unverified/"
cp build_dir/target-*/linux-ramips_mt7620/"linux-$kernel"/.config "$work/output/kernel.config"
grep -Eq '^CONFIG_NET_UDP_TUNNEL=[ym]$' "$work/output/kernel.config"
python3 "$repo/tools/mi-router-r3/verify.py" "$target" "$work/output" "$version" "$kernel"
rm -r "$work/output/unverified"
cp .config "$work/output/config.buildinfo"
cp "$target/feeds.buildinfo" "$work/output/"
cp "$port/board.patch" "$port/seed.config" "$port/README.md" "$work/output/"
mkdir -p "$work/output/packages" "$work/output/sources"
find bin -type f -name "*.$package_extension" \( -name '*amneziawg*' -o -name 'kmod-*' -o -name 'xray-core*' -o -name 'luci-lib-uqr*' \) \
    -exec cp {} "$work/output/packages/" \;
cp dl/amneziawg-linux-kernel-module-*.tar.gz dl/amneziawg-tools-*.tar.gz "$work/output/sources/"
cp "$awg_luci_archive" "$work/output/sources/"
mkdir -p "$work/output/sources/recipes"
cp -a package/routewolf-awg package/routewolf-xray "$work/output/sources/recipes/"
(cd "$work/output"; find . -type f ! -name SHA256SUMS ! -name '*.log' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
