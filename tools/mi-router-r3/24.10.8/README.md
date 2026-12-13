# OpenWrt 24.10.8 для Xiaomi Mi Router 3 (R3)

Экспериментальный образ для `xiaomi,miwifi-r3`, MT7620A, заводской NAND 128 МБ,
штатного загрузчика и активного второго раздела ядра (`flag_boot_rootfs=1`).

Используется OpenWrt v24.10.8 (`0b795ce79e23b553aa184080c390f9ce92a2b6d4`).
[Порт stasrm/extrepo для 24.10.5](https://github.com/extrepo/openwrt/blob/main/24.10.5/patches/0001-MI-router-3-support-24.10.5.patch)
даёт описание платы, драйвер NAND, привязку аппаратной калибровки обеих радиокарт,
конфигурацию портов и формат образа. Сохранены оригинальные уведомления в исходниках.
Обновление использует штатный обработчик UBI OpenWrt и пишет ядро во второй слот.
ABI вычисляется при сборке, поэтому для kmod нужен комплект этой сборки.

В сборку входят LuCI с разделом управления пакетами, OPKG, драйверы 2,4 и 5 ГГц, dnsmasq-full с nftset,
conntrack-netlink, ip-tiny и AmneziaWG 3.1, скомпилированный вместе с ядром.
В LuCI можно создать интерфейс AmneziaWG через «Сеть → Интерфейсы», импортировать
конфигурацию, настроить пиры и параметры AWG 3.1 без RouteWolf. Включён полный
пакет [luci-proto-amneziawg 3.1.1](https://github.com/2Grey/awg-openwrt/tree/b757104ca63c04c9d11bf95dcaae42523cbf8552/luci-proto-amneziawg)
с русским переводом.
В образе также есть [Xray-core 26.11.9](https://github.com/XTLS/Xray-core/releases/tag/v26.11.9)
(MIPS little-endian, soft-float), TUN и curl. Xray запускает RouteWolf после выбора
профиля VLESS или пользователь со своей конфигурацией. RouteWolf устанавливается отдельно. Для модулей ядра используйте IPK этой сборки.
Источники AmneziaWG и лицензии указаны в [инструкции сборки пакетов](../../xwrt/README.md).

Воспроизведение в Linux: `bash tools/mi-router-r3/build.sh /tmp/r3-build 24.10.8`.
В `output` сохраняются sysupgrade, контрольные суммы, конфигурация сборки,
исходные изменения, IPK и результаты проверки образа. Для первой проверки
подключайтесь по кабелю и используйте `sysupgrade -T` на текущей прошивке.
Результат `-T` проверяет формат файла на текущей системе. Загрузка, Wi-Fi,
рукопожатие и скорость туннеля требуют испытания на самом R3.

## Podkop

Встроены зависимости Podkop 0.7.24, включая sing-box, curl, jq, bind-dig,
coreutils-base64 и kmod-nft-tproxy для ядра этого образа. Установка панели
и сервиса по выбору пользователя при работающих DNS и доступе к репозиториям

```sh
sh <(wget -O - https://raw.githubusercontent.com/itdoginfo/podkop/refs/heads/main/install.sh)
```

Перед установкой отключите другие службы, управляющие DNS и маршрутизацией,
включая RouteWolf. Для 128 МБ ОЗУ начните с небольших списков.
