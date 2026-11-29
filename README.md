[**Русский**](README.md) · [English](README.en.md)

<p align="center"><img src="docs/routewolf-logo.png" alt="RouteWolf" width="860"></p>

# RouteWolf

VPN-профили, подписки, маршрутизация по спискам и резервный туннель для OpenWrt. Управление через LuCI или SSH.

## Установка

```sh
/bin/uclient-fetch -O /tmp/routewolf-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/install.sh && sh /tmp/routewolf-install.sh
```

Запускайте на своём сервере/роутере с необходимыми правами. Перед запуском изучите скачанный скрипт.

## Основные команды

```sh
rw
rw update
```

## Работа и ограничения

Нужна совместимая OpenWrt с OPKG/APK и достаточным местом. Xray и подписки требуют больше памяти, чем простой WireGuard. Доступность пакетов зависит от прошивки. При отсутствии доступного туннеля новые подключения идут через WAN; это не строгий kill switch.

## Удаление

```sh
rw uninstall
```

[Подробная инструкция](GUIDE.ru.md) · [Releases](https://github.com/dagmagnat/RouteWolf/releases)
