# RouteWolf Beta r80 для Xiaomi AX3000T RD03v2

Комплект предназначен для ADCDS v1.14 Standard и ABI ядра
`6.12.94~22588d2e9f0a25da3a9864a6592f9e13-r1`.
Установщик проверяет плату, цель OpenWrt, ревизию и ABI до установки пакетов.

В комплект входят RouteWolf с панелью LuCI, dnsmasq-full 2.93-r4 с nftset,
ip-tiny, AmneziaWG 3.1 и нужные зависимости. Модули ядра и пакеты
AmneziaWG подписаны ключом ADCDS. Пакеты DNS и ip-tiny проверяются по
подписанному индексу OpenWrt 25.12.6. APK использует временный набор ключей
для этой операции. Постоянные репозитории и пакет procd сохраняются.

## Проверка и установка

Скопируйте архив `routewolf-install-v60-r80.tar.gz` в `/tmp` роутера.
Команды выполняются по SSH на роутере.

```sh
work=$(mktemp -d /tmp/routewolf-r80.XXXXXX) &&
tar -xzf /tmp/routewolf-install-v60-r80.tar.gz -C "$work" &&
cd "$work" &&
sh platforms/rd03v2-v1.14-standard/install-deps.sh check
```

Команда `check` запускает симуляцию APK с локальными пакетами. Если
проверка прошла, запустите обычную установку панели RouteWolf в той же папке.

```sh
ROUTEWOLF_BRANCH=testing sh ./install.sh --luci
```

После установки откройте «Службы → RouteWolf». VPN-профиль добавляется
отдельно. Архив не содержит ключей и пользовательских настроек. При
сохранении настроек проверяйте WAN, DNS и подключение к вашему серверу AWG.
