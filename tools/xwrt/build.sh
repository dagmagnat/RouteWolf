#!/usr/bin/env bash
# Build only in a disposable Linux directory, never on a router.
set -euo pipefail
source_dir=$(cd "$(dirname "$0")" && pwd)
work_dir=${1:?Usage: build.sh ABSOLUTE_EMPTY_BUILD_DIRECTORY}
[[ "$work_dir" = /* && ! -e "$work_dir" ]] || {
    echo 'Supply an absolute, new build directory.' >&2; exit 1;
}
mkdir -p "$work_dir/output"
exec > >(tee "$work_dir/output/build.log") 2>&1
sdk_name=x-wrt-sdk-26.10_b202611201234-ramips-mt7620_gcc-15.3.0_musl.Linux-x86_64
if [[ -n "${XWRT_SDK_ARCHIVE:-}" && -f "$XWRT_SDK_ARCHIVE" ]]; then
    cp "$XWRT_SDK_ARCHIVE" "$work_dir/sdk.tar.zst"
else
    curl --fail --location --retry 3 --proto '=https' --tlsv1.2 \
        "https://downloads.x-wrt.com/rom/sdk/$sdk_name.tar.zst" -o "$work_dir/sdk.tar.zst"
fi
sha256sum "$work_dir/sdk.tar.zst" | tee "$work_dir/output/sdk.sha256"
(cd "$work_dir"; sha256sum --check "$source_dir/sdk.sha256")
if [[ -n "${XWRT_SDK_ARCHIVE:-}" && ! -f "$XWRT_SDK_ARCHIVE" ]]; then
    cp "$work_dir/sdk.tar.zst" "$XWRT_SDK_ARCHIVE"
fi
tar --zstd -xf "$work_dir/sdk.tar.zst" -C "$work_dir"
sdk="$work_dir/$sdk_name"
[[ -d "$sdk/staging_dir" && -f "$sdk/include/kernel.mk" ]] || exit 1
cp -a "$source_dir/packages" "$sdk/package/routewolf-awg"
cd "$sdk"
make defconfig
cp .config "$work_dir/output/sdk.config"
find build_dir -name Module.symvers -o -name .vermagic -o -name kernel.release \
    | tee "$work_dir/output/kernel-files.txt"
find build_dir -name .vermagic -exec sh -c 'printf "%s: " "$1"; cat "$1"' sh {} \; \
    | tee "$work_dir/output/kernel-abi.txt"
cat >> .config <<'EOF'
CONFIG_PACKAGE_kmod-amneziawg=m
CONFIG_PACKAGE_amneziawg-tools=m
EOF
make defconfig
make -j2 package/routewolf-awg/kmod-amneziawg/compile V=s
make -j2 package/routewolf-awg/amneziawg-tools/compile V=s
find bin -type f \( -name '*amneziawg*.ipk' -o -name '*amneziawg*.apk' \) \
    -exec cp {} "$work_dir/output/" \;
find build_dir -name amneziawg.ko -exec file {} \; | tee "$work_dir/output/module-file.txt"
firmware=x-wrt-26.10-b202611201234-ramips-mt7620-xiaomi_miwifi-r3-squashfs-sysupgrade.bin
curl --fail --location --retry 3 --proto '=https' --tlsv1.2 \
    "https://downloads.x-wrt.com/rom/$firmware" -o "$work_dir/firmware.bin"
echo 'dcd174e13324eee70e238b4bef667ce44c5a511b9f19c10b4d9c619bbb19b13a  firmware.bin' \
    | (cd "$work_dir"; sha256sum --check)
python3 "$source_dir/verify_packages.py" "$work_dir/output" "$sdk" "$work_dir/firmware.bin"
cp "$source_dir/install-local.sh" "$work_dir/output/"
cp "$source_dir/smoke.sh" "$work_dir/output/"
mkdir -p "$work_dir/output/sources"
cp dl/amneziawg-linux-kernel-module-*.tar.gz dl/amneziawg-tools-*.tar.gz "$work_dir/output/sources/"
cp -a "$source_dir/packages" "$work_dir/output/sources/recipes"
