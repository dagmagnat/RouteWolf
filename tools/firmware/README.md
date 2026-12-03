# Archer C20(ISP) v5 — experimental 16 MiB flash conversion

This is a programmer-image preparation tool, not a RouteWolf installer change.
It targets the C20 **ISP** variant whose verified original dump has a single
128 KiB U-Boot, firmware at `0x20000`, and factory data at `0x7c0000..0x800000`.
It is **not** for the ordinary C20 v5 with the split U-Boot layout.

The base is the SHA256-pinned official OpenWrt **23.05.6 C20 v4** image.
The uncompressed kernel machine code, module ABI, GPIO definitions, MAC/EEPROM
references, network defaults and SquashFS root filesystem remain byte-identical.
The tool rebuilds the appended device tree, then repacks the kernel and TP-Link
header. This is a binary repack with a changed DTB, **not a full source build**.
CI independently checks the DTB with `dtc`, extracts SquashFS and reproduces the
payload byte-for-byte using upstream `mktplinkfw2`.

## Layout

| Physical offset | Size | Purpose |
| --- | --- | --- |
| `0x000000` | `0x020000` | Original bootloader, unchanged, read-only |
| `0x020000` | `0x7a0000` | First firmware segment |
| `0x7c0000` | `0x010000` | Original config, unchanged, read-only |
| `0x7d0000` | `0x030000` | Original MAC, romfile and radio data, unchanged, read-only |
| `0x800000` | `0x800000` | Additional firmware segment |

The existing built-in `CONFIG_MTD_VIRT_CONCAT=y` driver joins the two firmware
segments into a logical `firmware` partition of `0xfa0000` bytes. The kernel stays
entirely in the first physical segment. Factory offsets are never moved because
the owner's bootloader contains a fixed MAC read address. No bootloader patch or
Breed from another model is used. Physical firmware segments have no split-parser
compatible property; only the logical firmware is split into kernel/rootfs/data.

## Build and local assembly

```sh
python3 tools/firmware/c20_isp_16m.py download --output official.bin
python3 tools/firmware/c20_isp_16m.py prepare --source official.bin --out generic --lzma-tool /path/to/openwrt/lzma
python3 tools/firmware/c20_isp_16m.py assemble \
  --dump /private/read1.bin --read2 /private/read2.bin \
  --payload generic/firmware-16m-payload.bin \
  --output /private/Archer-C20-ISP-16MiB-23.05.6-programmer-EXPERIMENTAL.bin
```

Assembly requires two identical independent 8 MiB reads. It checks the original
bootloader signature, EEPROM identifiers and payload layout. Both bootloader and
the entire original protected factory area must remain byte-identical at their
original offsets. Output is exactly **16,777,216 bytes**, with SHA256 and a report.
Do not upload owner dumps or assembled programmer images to GitHub: they contain
device-specific data and possibly owner settings. CI uses synthetic data only.
The encoder is LZMA SDK 4.65 with the OpenWrt 23.05.6 patches (built by the workflow).
It emits the known-size LZMA stream expected by the stock U-Boot decoder.

## Hardware validation remains necessary

Passing CI is not a hardware test. First use requires programmer write/read-back
verification, then a UART boot log and checks of LAN/WAN, both Wi-Fi bands, MACs,
available overlay space, persistence across reboot and OpenWrt/RouteWolf packages.
Keep the original 8 MiB chip and both verified dumps as recovery material.

The output is **only for a 16 MiB replacement chip written by a programmer**.
Never upload it to the factory web UI, use it on the original 8 MiB chip, or feed it
to `sysupgrade`. The generic payload is an intermediate file, not a full dump.
Do not apply ordinary v4/v5 sysupgrade images after conversion: they replace the
custom DTB and lose this layout. A future upgrade needs the same conversion.
Stock TFTP recovery is still limited by its original hard-coded firmware range;
programmer restoration is the reliable rollback path for the modified device.

## Sources

- [Official 23.05.6 binaries and checksums](https://archive.openwrt.org/releases/23.05.6/targets/ramips/mt76x8/)
- [C20 ISP/v4 compatibility reports](https://github.com/openwrt/openwrt/issues/16428)
- [Original v4 flash layout](https://github.com/openwrt/openwrt/blob/v23.05.6/target/linux/ramips/dts/mt7628an_tplink_8m.dtsi)
- [MTD concat driver](https://github.com/openwrt/openwrt/blob/v23.05.6/target/linux/generic/pending-5.15/497-mtd-mtdconcat-add-dt-driver-for-concat-devices.patch)
- [Upstream TP-Link image utility](https://github.com/openwrt/firmware-utils/blob/1638f3755972e25abd14055369465bd6e253a6d7/src/mktplinkfw2.c)

Upstream kernel, DTB and rootfs licenses remain applicable. Obtain the corresponding
OpenWrt source from tag `v23.05.6`; the exact device-tree changes are expressed in
`make_tree()` in this directory. No donor router calibration data are distributed.
