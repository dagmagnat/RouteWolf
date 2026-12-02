# AmneziaWG для X-Wrt на Xiaomi R3

Экспериментальная сборка для **X-WRT 26.10_b202611201234**, `ramips/mt7620`,
`mipsel_24kc`, `xiaomi,miwifi-r3`. Пока не прошла проверку на устройстве.
Модуль нельзя устанавливать на X-Wrt 26.04 или обычный OpenWrt.

Сборка запускается в GitHub Actions при изменении этой папки в `testing`.
Linux-команда для повторения: `bash tools/xwrt/build.sh /tmp/new-xwrt-build`.
Каталог должен быть новым. Результаты, зависимости ядра и журнал сохраняются
в `output`. Прошивка, маршруты и настройки роутера при сборке не изменяются.

Исходники закреплены по Git-коммитам и SHA-256 архивов:

- [Модуль AmneziaWG 3.1](https://github.com/amnezia-vpn/amneziawg-linux-kernel-module/tree/63ed35de3d3f135b17e8eae0b84949e7700303be), GPL-2.0.
- [Утилита awg 3.1](https://github.com/amnezia-vpn/amneziawg-tools/tree/ee0f0a9aa34ff0a0da4b3433b9512781cfe02843), GPL-2.0.
- [Обработчик netifd и watchdog](https://github.com/2Grey/awg-openwrt/tree/b757104ca63c04c9d11bf95dcaae42523cbf8552/amneziawg-tools/files),
  Apache-2.0 для обработчика, GPL-2.0 для watchdog; авторы указаны в самих
  файлах, которые сохранены без изменений.
- [Официальный SDK X-Wrt](https://downloads.x-wrt.com/rom/sdk/).

SDK содержит Linux **6.18.64**. SHA-256 SDK закреплён в `sdk.sha256` после
загрузки по HTTPS с официального сайта. Дополнительно сборка извлекает
оригинальную прошивку (её SHA-256 сверен с официальным `sha256sums.txt`) и
сравнивает полную зависимость `kernel`, включая ABI, с модулем. Сборка
останавливается при несовпадении.

После сборки необходимо сравнить зависимость `kernel` пакета с установленной
прошивкой, проверить загрузку модуля и netifd, затем рукопожатие, TCP/UDP,
обычный WAN при отключённом VPN и расход RAM. Успешная компиляция этого не заменяет.
