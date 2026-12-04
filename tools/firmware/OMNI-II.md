# Keenetic Omni II — measured WAN/LAN correction

The owner's unmodified 8 MiB board (`zyxel,keenetic-omni-ii`, MT7620N,
64 MiB RAM) ran OpenWrt 25.12.0. With the upstream router in its blue Internet
socket and a PC in a yellow socket, hardware switch port 4 carried the upstream
network, while the default configuration assigned WAN to port 0 and placed
port 4 in LAN. A DHCP probe on `br-lan` obtained a lease from the upstream
192.168.101.1, and Wi-Fi clients alternated between its subnet and 192.168.1.x.

Changing only the VLAN membership to LAN `0 1 2 3 6t`, WAN `4 6t` restored
the router's WAN DHCP lease/default route/DNS. The wired PC renewed its
192.168.1.x lease and completed HTTPS through the router; the Wi-Fi client's
subsequent DHCP exchange obtained 192.168.1.x. A repeated LAN probe no longer
received upstream DHCP. Do not infer the physical yellow-port numbering from
hardware switch numbers: only their LAN membership and the blue WAN are mapped.

A real reboot then exposed an additional startup window: before userspace
applied the saved VLANs, the wired PC obtained an upstream DHCP lease again.
Renewing its lease after startup restored the correct LAN address. The original
DTB's `mediatek,portmap = "wllll"` is consumed by `mt7530_find_mapping()` in
the switch driver, whose defaults assign port 0 to WAN and port 4 to LAN.
Both new image capacities therefore change this early mapping to `llllw` as
well as the userspace defaults. This kernel-startup correction has **not** been
boot-tested. The live configuration-only correction cannot eliminate that
kernel initialization window without changing the booted image. Do not describe
the original running firmware as completely fixed across startup.

## Outputs and preservation

The tool starts from SHA-pinned official 23.05.6, 24.10.8 and 25.12.0 sysupgrade
images, preserving all installed packages. The only existing rootfs file changed
is `/etc/board.d/02_network`: Omni II gets its own corrected case; neighboring
models keep their original mapping. One first-boot script migrates only the
exact original pair of VLANs, skipping custom VLAN configurations. File content,
ownership, permission bits, symlinks and special devices are checked after
SquashFS reconstruction. The original SquashFS block size and XZ compression
are retained. No private settings, Wi-Fi keys or original device data enter CI.

Both capacities change the DTB's initial switch mapping from `wllll` to `llllw`.
The **8 MiB sysupgrade** retains the original flash layout and model.
The **16 MiB sysupgrade** additionally changes the appended DTB firmware partition from
`0x50000 + 0x7b0000` to `0x50000 + 0xfb0000`, model label and upgrade
compatibility property. Kernel machine code, MAC/calibration references,
GPIOs and the other DTB properties remain unchanged. The original known-size
LZMA format is retained; uImage and fwtool CRCs are recalculated. Official
signatures are removed rather than copied onto altered images.

Both repacked images are **UNTESTED on hardware**, independently of the live
configuration fix. CI checks content preservation and upstream `dumpimage`/
`fwtool` acceptance; it does not prove cold boot or replacement-flash support.
No firmware installation is performed by the tool or workflow.

## First physical conversion to 16 MiB

Original protected regions stay at their existing addresses:

| Offset | Size | Purpose |
| --- | --- | --- |
| 0 | 0x30000 | Original U-Boot |
| 0x30000 | 0x10000 | Original environment |
| 0x40000 | 0x10000 | Original factory/MAC/Wi-Fi EEPROM |
| 0x50000 | 0xfb0000 | Firmware and overlay |

First conversion requires the owner's **private full programmer image**, an
appropriate physical 16 MiB chip, write/read-back verification, and a UART boot
log. Bootloader support for the replacement chip has not been established.
Full programmer images contain private original board data and must not be
published or uploaded into LuCI. Two independently read original 8 MiB files
with identical protected data are required for assembly; existing outputs and
backups cannot be overwritten.

The 16 MiB sysupgrade belongs to compatibility family **2.0**. Stock 8 MiB
devices in family 1.0 must reject it; never use force. After a private programmer
conversion, first boot recognizes the expanded firmware MTD size and records
family 2.0 for subsequent dedicated upgrades. Standard 8 MiB images thereafter
are incompatible: do not replace the custom DTB or bypass compatibility checks.

Require cold/warm starts, complete RAM checks, all physical Ethernet ports,
DHCP, WAN isolation, Wi-Fi, and persistent writes into the added flash region
before describing a converted device as tested. No RAM expansion is performed.

```sh
python3 tools/firmware/omni_ports.py download --version 24.10.8 --output official.bin
sudo python3 tools/firmware/omni_ports.py prepare --source official.bin \
  --version 24.10.8 --out output --encoder /path/to/lzma-known-size
python3 tools/firmware/omni_ports.py assemble --read1 /private/read1.bin \
  --read2 /private/read2.bin --payload output/*16MiB-UNTESTED-payload.bin \
  --output /private/Omni-II-16MiB-PROGRAMMER-UNTESTED.bin
```

Official source tags are v23.05.6/v24.10.8/v25.12.0. The Python DTB and rootfs
transformation expresses the complete source changes. The port correction is
specific to the measured board; other hardware revisions need their own checks.
