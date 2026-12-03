[Русский](README.md) · [**English**](README.en.md)

<p align="center"><img src="docs/routewolf-logo.png" alt="RouteWolf" width="860"></p>

# RouteWolf

VPN profiles, subscriptions, list-based routing and a backup tunnel for OpenWrt. Manage through LuCI or SSH.

## Stable installation

```sh
/bin/uclient-fetch -O /tmp/routewolf-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/install.sh && ROUTEWOLF_BRANCH=main sh /tmp/routewolf-install.sh
```

Run on your own server/router with the required privileges. Review the downloaded script before running it.

This installs the stable `main` branch. Use the separate Beta command at the bottom of this page to try upcoming features.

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

## Beta installation

**Beta is a preview release for testing.** New features are still under development and may be unstable. Use a dedicated test router and save its settings first.

```sh
/bin/uclient-fetch -O /tmp/routewolf-beta-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/testing/install-beta.sh && sh /tmp/routewolf-beta-install.sh
```

This entry point always selects Beta (the internal `testing` branch), regardless of a previous channel environment variable. The installer displays the Beta warning and repeats the channel after successful installation. Subsequent `rw update` commands retain that channel. A download failure never switches to stable automatically.

[Beta updates and returning to stable (Russian)](https://github.com/dagmagnat/RouteWolf/blob/testing/TESTING.md).
