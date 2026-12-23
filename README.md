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

Во вкладке «Списки» нажмите «Редактировать списки», чтобы добавить свои домены и IP или удалить ненужные строки библиотеки. «Сохранить и применить» сразу обновляет маршрутизацию. Свои записи и исключения сохраняются при обновлении библиотеки.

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

[Подробнее о Beta, обновлении и возврате на стабильную версию](TESTING.md).

### Xiaomi Mi Router 4A Gigabit Edition RD05 (Realtek RTL8197F)

| Сборка прошивки | Ядро | Пакеты RouteWolf Beta |
| --- | --- | --- |
| [OpenWrt 24.10-SNAPSHOT r0-890a150](platforms/rd05-r0-890a150/README.md) | 6.6.114 | dnsmasq с nftset, AmneziaWG 3.1 через TUN |

### Xiaomi AX3000T RD03v2 (Qualcomm IPQ5018)

| Сборка прошивки | Ядро | Пакеты RouteWolf Beta |
| --- | --- | --- |
| [ADCDS v1.14 Standard](https://github.com/ADCDS/openwrt-xiaomi-ax3000t-rd03v2/releases/tag/v1.14), OpenWrt SNAPSHOT `r35297-25ee12629e` | `6.12.94` | [Автономный комплект r80](releases/routewolf-install-v60-r80.tar.gz): AmneziaWG 3.1, модуль `conntrack-netlink`, `dnsmasq-full` с nftset, `ip-tiny` и их зависимости. [Предварительная проверка и установка](platforms/rd03v2-v1.14-standard/README.ru.md). |
| [ADCDS v2.1.4](https://github.com/ADCDS/openwrt-xiaomi-ax3000t-rd03v2/releases/tag/v2.1.4), OpenWrt SNAPSHOT `r0+38072-a673900609` | `6.18.55` | AmneziaWG 3.1 и модули из подписанного репозитория самой прошивки. [Как проверяется совместимость](TESTING.md#xiaomi-ax3000t-rd03v2-с-adcds-v214). |

Пакеты ядра привязаны к ABI конкретной сборки. Для v1.14 установщик дополнительно проверяет, что используется вариант Standard. [Источники пакетов](docs/rd03v2-package-sources.md).
