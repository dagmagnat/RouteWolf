[**Русский**](README.md) · [English](README.en.md)

<p align="center"><img src="docs/routewolf-logo.png" alt="RouteWolf" width="860"></p>

# RouteWolf

VPN-профили, подписки, маршрутизация по спискам и резервный туннель для OpenWrt. Управление через LuCI или SSH.

## Установка стабильной версии

```sh
/bin/uclient-fetch -O /tmp/routewolf-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/install.sh && ROUTEWOLF_BRANCH=main sh /tmp/routewolf-install.sh
```

Запускайте на своём сервере/роутере с необходимыми правами. Перед запуском изучите скачанный скрипт.

Это обычная установка из стабильной ветки `main`. Для испытания новых функций используйте отдельную Beta-команду внизу страницы.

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

## Установка Beta-версии

**Beta — предварительная версия для тестирования.** Здесь тестируются новые функции, которые ещё находятся в разработке и могут работать нестабильно. Используйте её на выделенном тестовом роутере и предварительно сохраните настройки.

```sh
/bin/uclient-fetch -O /tmp/routewolf-beta-install.sh https://raw.githubusercontent.com/dagmagnat/RouteWolf/testing/install-beta.sh && sh /tmp/routewolf-beta-install.sh
```

Эта ссылка всегда выбирает Beta-канал (внутренняя ветка `testing`), независимо от переменных предыдущего запуска. Установщик показывает предупреждение Beta, а после успешной установки повторяет название канала. Последующие `rw update` сохраняют выбранный канал. При ошибке загрузки автоматического перехода на стабильную версию нет.

[Подробнее о Beta, обновлении и возврате на стабильную версию](https://github.com/dagmagnat/RouteWolf/blob/testing/TESTING.md).
