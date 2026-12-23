# Xiaomi Mi Router 4A Gigabit Edition RD05

RouteWolf Beta поддерживает сборку OpenWrt 24.10-SNAPSHOT `r0-890a150`.
Цель сборки `realtek/rtl8197f`, архитектура `mipsel_24kc`, ABI ядра
`6.6.114~655b45e08d2b8e0a6ef18fdd2c9c495a-r1`.

- Для маршрутизации по доменам устанавливается `dnsmasq` 2.93 с поддержкой
  `nftset` и с сохранением настроек DNS и DHCP. Сборка не использует опцию
  `conntrack` самого dnsmasq, поэтому ей не нужен модуль
  `kmod-nf-conntrack-netlink`. Системный conntrack OpenWrt продолжает работать.
- AmneziaWG 3.1 работает через `amneziawg-go` и TUN. Пользовательский
  профиль задаётся в LuCI после установки. Если после первой установки
  протокол ещё не виден в LuCI, перезагрузите роутер.
- Комплект рассчитан на указанную ревизию. Установщик сверяет плату, ABI
  и SHA-256 каждого пакета. Для обычных IPK нужны доступные подписанные
  репозитории в конфигурации opkg.

Пакет DNS использует [dnsmasq 2.93](https://sources.openwrt.org/dnsmasq-2.93.tar.xz)
с [патчами OpenWrt 24.10.8](https://github.com/openwrt/openwrt/tree/v24.10.8/package/network/services/dnsmasq/patches).
Сборочные опции штатного пакета RD05 сохранены, добавлена `HAVE_NFTSET`.
Штатный пакет для отката и `kmod-tun` взяты из образа и комплекта
[прошивки RD05](https://github.com/tobyw121/Openwrt_RTL/commit/890a15058a4824d55d9cbc8b75c732c1b0ef80a2).
AmneziaWG собран из [amneziawg-go 3.1.20261116](https://github.com/amnezia-vpn/amneziawg-go/releases/tag/v3.1.20261116).
CLI и LuCI взяты из [подписанного репозитория 2Grey](https://2grey.github.io/awg-openwrt/24.10.8/ramips/rt305x/).
