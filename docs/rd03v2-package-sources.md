# Package sources for Xiaomi AX3000T RD03v2

RouteWolf r79 includes the original APKs for ADCDS v1.14 Standard. The kit
uses the package metadata and signatures distributed by the suppliers.

| Files | Binary source | Source code and build information |
| --- | --- | --- |
| `platforms/rd03v2-v1.14-standard/adcds/` | [ADCDS v1.14 release, default kmods archive](https://github.com/ADCDS/openwrt-xiaomi-ax3000t-rd03v2/releases/tag/v1.14) | [ADCDS v1.14 build tree and source instructions](https://github.com/ADCDS/openwrt-xiaomi-ax3000t-rd03v2/tree/v1.14), [AmneziaWG source links and version pins](https://github.com/ADCDS/openwrt-xiaomi-ax3000t-rd03v2/blob/v1.14/docs/amneziawg.md) |
| `platforms/rd03v2-v1.14-standard/openwrt/` | [OpenWrt 25.12.6 aarch64_cortex-a53 base feed](https://downloads.openwrt.org/releases/25.12.6/packages/aarch64_cortex-a53/base/) | [OpenWrt 25.12.6 build tree](https://github.com/openwrt/openwrt/tree/v25.12.6), [upstream source archives](https://sources.openwrt.org/) |
| `openwrt-25.12.pem` | [OpenWrt public package-signing key](https://git.openwrt.org/keyring/tree/apk/openwrt-25.12.pem) | [OpenWrt keyring source](https://git.openwrt.org/keyring/) |

Upstream license identifiers and source metadata are retained in the APKs.
`SHA256SUMS` in the kit lists the exact package files. Installation uses the
signed index locally and leaves the configured repositories and keyring intact.
