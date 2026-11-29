[Русский](README.md) · [**English**](README.en.md)

<p align="center"><img src="docs/routewolf-logo.png" alt="RouteWolf" width="860"></p>

# RouteWolf

VPN profiles, subscriptions, list-based routing and a backup tunnel for OpenWrt. Manage through LuCI or SSH.

## Installation

```sh
/bin/uclient-fetch -O /tmp/routewolf-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/install.sh && sh /tmp/routewolf-install.sh
```

Run on your own server/router with the required privileges. Review the downloaded script before running it.

## Main commands

```sh
rw
rw update
```

## Operation and limits

Requires compatible OpenWrt with OPKG/APK and sufficient storage. Xray/subscriptions need more memory than basic WireGuard. Package availability depends on firmware. When no tunnel is available, new connections use WAN; this is not a strict kill switch.

## Removal

```sh
rw uninstall
```

[Detailed guide (Russian)](GUIDE.ru.md) · [Releases](https://github.com/dagmagnat/RouteWolf/releases)
