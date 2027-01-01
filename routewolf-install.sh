#!/bin/sh

#set -x
PROJECT_VERSION="v60-luci"
ROUTEWOLF_VERSION_FILE="/etc/routewolf/installed_version"

# Persisted across installs/updates so a re-run can tell "what did this router
# already have" from "what does this script bring". Absent on any router set
# up before this marker existed - that is a normal, expected state, not an
# error, and is reported as such rather than as a blank/confusing value.
read_installed_version() {
    [ -f "$ROUTEWOLF_VERSION_FILE" ] && cat "$ROUTEWOLF_VERSION_FILE" 2>/dev/null
}

write_installed_version() {
    mkdir -p /etc/routewolf 2>/dev/null
    printf '%s\n' "$PROJECT_VERSION" > "$ROUTEWOLF_VERSION_FILE" 2>/dev/null
}

# Project defaults for RouteWolf.
# Lists are read from GitHub RAW links. By default they are stored in this repository,
# but you can move lists to a separate repo later by changing DEFAULT_LISTS_REPO/BRANCH.
DEFAULT_PROJECT_REPO="dagmagnat/RouteWolf"
DEFAULT_LISTS_REPO="${ROUTEWOLF_LISTS_REPO:-${ROUTING_OPENWRT_LISTS_REPO:-dagmagnat/RouteWolf}}"
DEFAULT_LISTS_BRANCH="${ROUTEWOLF_LISTS_BRANCH:-${ROUTING_OPENWRT_LISTS_BRANCH:-main}}"
DEFAULT_LISTS_BASE_URL="https://raw.githubusercontent.com/${DEFAULT_LISTS_REPO}/${DEFAULT_LISTS_BRANCH}/lists"
DEFAULT_DOMAIN_LIST_URL="${ROUTEWOLF_DOMAINS_URL:-${ROUTING_OPENWRT_DOMAINS_URL:-${DEFAULT_LISTS_BASE_URL}/domains-dnsmasq-nfset.lst}}"
DEFAULT_IPV4_LIST_URL="${ROUTEWOLF_IPV4_URL:-${ROUTING_OPENWRT_IPV4_URL:-${DEFAULT_LISTS_BASE_URL}/ipv4.lst}}"
DEFAULT_IPV6_LIST_URL="${ROUTEWOLF_IPV6_URL:-${ROUTING_OPENWRT_IPV6_URL:-${DEFAULT_LISTS_BASE_URL}/ipv6.lst}}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
[ -f "$SCRIPT_DIR/routewolf-install.sh" ] || SCRIPT_DIR="$(pwd)"

# Safe defaults. 1 = use, 0 = skip.
# Domain and IPv4 CIDR routing are enabled by default. IPv6, DNS redirect and blackhole are OFF by default
# so ordinary WAN internet is not broken if VPN/list/DNS is unavailable.
DEFAULT_USE_DOMAIN_LIST="1"
DEFAULT_USE_IPV4_LIST="1"
DEFAULT_IPV6_SUPPORT="0"
DEFAULT_DNS_REDIRECT="0"
DEFAULT_FAIL_MODE="open"
# Safe MTU defaults for small OpenWrt routers and Smart TV/YouTube playback.
# Can be overridden before install/update, e.g. ROUTEWOLF_WG_MTU=1360 sh install.sh
DEFAULT_WG_MTU="${ROUTEWOLF_WG_MTU:-1280}"
DEFAULT_AWG_MTU="${ROUTEWOLF_AWG_MTU:-1280}"
DEFAULT_TUN_MTU="${ROUTEWOLF_TUN_MTU:-1280}"
FORCE_REINSTALL="0"
[ "$1" = "--reinstall" ] && FORCE_REINSTALL="1"

# Universal downloader for OpenWrt/X-WRT/ImmortalWrt builds.
# Prefer the native client by absolute path so wget-nossl cannot shadow it.
wget_has_no_check() { wget --help 2>&1 | grep -q -- '--no-check-certificate'; }

download_url_to_file() (
    # A subshell keeps helper variables and positional arguments out of callers.
    _rw_url="$1"
    _rw_out="$2"
    _rw_header="${3:-}"
    [ -n "$_rw_url" ] && [ -n "$_rw_out" ] || return 1
    rm -f "$_rw_out"

    _rw_native="$(command -v uclient-fetch 2>/dev/null)"
    [ ! -x /bin/uclient-fetch ] || _rw_native="/bin/uclient-fetch"
    if [ -n "$_rw_native" ] &&
        { [ -z "$_rw_header" ] || "$_rw_native" --help 2>&1 | grep -q -- '--header'; }; then
        set -- -T 30 -O "$_rw_out"
        [ -z "$_rw_header" ] || set -- "$@" "--header=$_rw_header"
        "$_rw_native" "$@" "$_rw_url" && [ -s "$_rw_out" ] && return 0
        rm -f "$_rw_out"
    fi
    if command -v curl >/dev/null 2>&1; then
        set -- -fSL --connect-timeout 15 --max-time 180 --retry 1
        [ -z "$_rw_header" ] || set -- "$@" -H "$_rw_header"
        curl "$@" "$_rw_url" -o "$_rw_out" && [ -s "$_rw_out" ] && return 0
        rm -f "$_rw_out"
    fi
    if command -v wget >/dev/null 2>&1 &&
        { [ -z "$_rw_header" ] || wget --help 2>&1 | grep -q -- '--header'; }; then
        set -- -T 30 -O "$_rw_out"
        [ -z "$_rw_header" ] || set -- "$@" "--header=$_rw_header"
        wget "$@" "$_rw_url" && [ -s "$_rw_out" ] && return 0
        rm -f "$_rw_out"
    fi
    return 1
)

# Colors are used only for orientation during install.
# Green = success/active, yellow = warning/planned, red = cancel/error/delete, blue = section.
C_RESET="\033[0m"
C_RED="\033[31;1m"
C_GREEN="\033[32;1m"
C_YELLOW="\033[33;1m"
C_BLUE="\033[34;1m"
C_CYAN="\033[36;1m"

clear_screen() { command -v clear >/dev/null 2>&1 && clear; }

is_ru() { [ "${ROUTEWOLF_LANG:-${ROUTING_OPENWRT_LANG:-en}}" = "ru" ]; }
msg() { if is_ru; then echo "$2"; else echo "$1"; fi; }
msgc() {
    _color="$1"; _en="$2"; _ru="$3"
    if is_ru; then printf "%b%s%b\n" "$_color" "$_ru" "$C_RESET"; else printf "%b%s%b\n" "$_color" "$_en" "$C_RESET"; fi
}
prompt() { if is_ru; then printf "%s" "$2"; else printf "%s" "$1"; fi; }


# Compact installer UI. It is intentionally BusyBox-/ash-friendly.
ui_label() { prompt "$1" "$2"; }

ui_header() {
    _title="$1"
    printf "\n%b========================================%b\n" "$C_BLUE" "$C_RESET"
    printf "%b        %s%b\n" "$C_CYAN" "$_title" "$C_RESET"
    printf "%b========================================%b\n" "$C_BLUE" "$C_RESET"
}

ui_progress() {
    _cur="$1"; _total="$2"; _label="$3"
    [ -n "$_total" ] || _total=1
    [ "$_total" -gt 0 ] 2>/dev/null || _total=1
    _percent=$(( _cur * 100 / _total ))
    [ "$_percent" -gt 100 ] 2>/dev/null && _percent=100
    _filled=$(( _percent / 2 ))
    _empty=$(( 50 - _filled ))
    _bar=""; _i=0
    while [ "$_i" -lt "$_filled" ]; do _bar="${_bar}#"; _i=$(( _i + 1 )); done
    _i=0
    while [ "$_i" -lt "$_empty" ]; do _bar="${_bar}-"; _i=$(( _i + 1 )); done
    printf "%b[%s]%b %3d%%  %s\n" "$C_BLUE" "$_bar" "$C_RESET" "$_percent" "$_label"
}

ui_step_begin() {
    INSTALL_STEP=$(( ${INSTALL_STEP:-0} + 1 ))
    ui_progress "$INSTALL_STEP" "${INSTALL_TOTAL_STEPS:-1}" "$1"
    printf " %b├─%b %s...\n" "$C_CYAN" "$C_RESET" "$1"
}

ui_step_ok() {
    printf " %b└─ [OK]%b %s\n\n" "$C_GREEN" "$C_RESET" "$1"
}

ui_step_warn() {
    printf " %b└─ [WARN]%b %s\n\n" "$C_YELLOW" "$C_RESET" "$1"
}

ui_step_error() {
    _label="$1"; _rc="$2"
    printf " %b└─ [ERROR]%b %s\n" "$C_RED" "$C_RESET" "$_label"
    if is_ru; then
        echo "Причина: шаг завершился с кодом $_rc. Проверьте вывод выше: обычно там виден пакет, команда или конфиг, на котором произошёл сбой."
    else
        echo "Reason: the step exited with code $_rc. Check the output above: it usually shows the package, command or config that failed."
    fi
    echo ""
}

run_step() {
    _label="$1"; shift
    ui_step_begin "$_label"
    "$@"
    _rc="$?"
    if [ "$_rc" -eq 0 ]; then
        ui_step_ok "$_label"
        return 0
    fi
    ui_step_error "$_label" "$_rc"
    return "$_rc"
}

quiet_cmd() {
    _log="$1"; shift
    [ -n "$_log" ] || _log="/tmp/routewolf-command.log"
    "$@" >"$_log" 2>&1
    _rc="$?"
    if [ "$_rc" -ne 0 ]; then
        if is_ru; then
            echo "Команда завершилась ошибкой. Последние строки вывода:"
        else
            echo "Command failed. Last output lines:"
        fi
        tail -n 25 "$_log" 2>/dev/null || cat "$_log" 2>/dev/null
    fi
    return "$_rc"
}


ask_line() {
    _en="$1"; _ru="$2"; _var="$3"
    printf "%s\n" "$(prompt "$_en" "$_ru")"
    read -r "$_var"
}

ask_same_line() {
    _en="$1"; _ru="$2"; _var="$3"
    printf "%s" "$(prompt "$_en" "$_ru")"
    read -r "$_var"
}



migrate_legacy_paths() {
    # v34 rename: routing-openwrt/domain-routing -> RouteWolf.
    # Keep old installs working by copying old configs into new paths.
    mkdir -p /etc/routewolf
    if [ ! -f /etc/routewolf/route.conf ] && [ -f /etc/domain-routing-route.conf ]; then
        cp /etc/domain-routing-route.conf /etc/routewolf/route.conf 2>/dev/null || true
    fi
    if [ ! -f /etc/routewolf/user.conf ] && [ -f /etc/domain-routing-user.conf ]; then
        cp /etc/domain-routing-user.conf /etc/routewolf/user.conf 2>/dev/null || true
    fi
    if [ ! -d /etc/routewolf/lists ] && [ -d /etc/domain-routing/lists ]; then
        mkdir -p /etc/routewolf
        cp -a /etc/domain-routing/lists /etc/routewolf/ 2>/dev/null || true
    fi
}

choose_language() {
    [ -n "${ROUTEWOLF_LANG:-}" ] && return
    clear_screen
    ui_header "RouteWolf"
    echo "1) English"
    echo "2) Русский"
    echo ""
    while true; do
        printf "Select language / Выберите язык [2]: "
        read -r RO_LANG_CHOICE
        RO_LANG_CHOICE=${RO_LANG_CHOICE:-2}
        case "$RO_LANG_CHOICE" in
            1|en|EN|english|English) ROUTEWOLF_LANG="en"; export ROUTEWOLF_LANG; break ;;
            2|ru|RU|русский|Русский) ROUTEWOLF_LANG="ru"; export ROUTEWOLF_LANG; break ;;
            *) printf "%bChoose 1 or 2 / Выберите 1 или 2%b\n" "$C_RED" "$C_RESET" ;;
        esac
    done
    clear_screen
}
pause_screen() {
    echo ""
    if is_ru; then read -r -p "Нажмите Enter для продолжения..." _pause; else read -r -p "Press Enter to continue..." _pause; fi
}

is_back() { [ "$1" = "?" ] || [ "$1" = "back" ] || [ "$1" = "назад" ]; }

router_resource_summary() {
    FLASH_TOTAL_KB=$(df -k / 2>/dev/null | awk 'NR==2 {print $2+0}')
    FLASH_FREE_KB=$(df -k / 2>/dev/null | awk 'NR==2 {print $4+0}')
    RAM_TOTAL_KB=$(awk '/MemTotal/ {print $2+0}' /proc/meminfo 2>/dev/null)
    RAM_FREE_KB=$(awk '/MemAvailable/ {print $2+0}' /proc/meminfo 2>/dev/null)
    [ -n "$RAM_FREE_KB" ] || RAM_FREE_KB=$(awk '/MemFree/ {print $2+0}' /proc/meminfo 2>/dev/null)
    FLASH_TOTAL_MB=$((FLASH_TOTAL_KB/1024))
    FLASH_FREE_MB=$((FLASH_FREE_KB/1024))
    RAM_TOTAL_MB=$((RAM_TOTAL_KB/1024))
    RAM_FREE_MB=$((RAM_FREE_KB/1024))
    if is_ru; then
        echo "Ресурсы роутера: flash ${FLASH_TOTAL_MB}MB всего, ${FLASH_FREE_MB}MB свободно; RAM ${RAM_TOTAL_MB}MB всего, ${RAM_FREE_MB}MB доступно"
    else
        echo "Router resources: flash ${FLASH_TOTAL_MB}MB total, ${FLASH_FREE_MB}MB free; RAM ${RAM_TOTAL_MB}MB total, ${RAM_FREE_MB}MB available"
    fi
}

routewolf_proxy_ram_sufficient() {
    # MemTotal is the RAM actually available to Linux after hardware reservations.
    awk '/^MemTotal:/ { enough = ($2 >= 65536); exit } END { exit !enough }' /proc/meminfo
}

require_proxy_ram() {
    routewolf_proxy_ram_sufficient && return 0
    msgc "$C_RED" "Sing-box, Xray and Outline require at least 64 MiB of RAM reported by Linux. Choose AmneziaWG, WireGuard or OpenVPN." \
        "Для Sing-box, Xray и Outline нужно не менее 64 МиБ RAM по данным Linux. Выберите AmneziaWG, WireGuard или OpenVPN."
    return 1
}

profile_local_file() {
    profile="$1"; kind="$2"
    case "$profile:$kind" in
        full:domains) echo "$SCRIPT_DIR/lists/domains-dnsmasq-nfset.lst" ;;
        full:ipv4) echo "$SCRIPT_DIR/lists/ipv4.lst" ;;
        full:ipv6) echo "$SCRIPT_DIR/lists/ipv6.lst" ;;
        *:domains) echo "$SCRIPT_DIR/lists/profiles/$profile/domains.lst" ;;
        *:ipv4) echo "$SCRIPT_DIR/lists/profiles/$profile/ipv4.lst" ;;
        *:ipv6) echo "$SCRIPT_DIR/lists/profiles/$profile/ipv6.lst" ;;
    esac
}

profile_url() {
    profile="$1"; kind="$2"
    case "$profile:$kind" in
        full:domains) echo "$DEFAULT_DOMAIN_LIST_URL" ;;
        full:ipv4) echo "$DEFAULT_IPV4_LIST_URL" ;;
        full:ipv6) echo "$DEFAULT_IPV6_LIST_URL" ;;
        *:domains) echo "$DEFAULT_LISTS_BASE_URL/profiles/$profile/domains.lst" ;;
        *:ipv4) echo "$DEFAULT_LISTS_BASE_URL/profiles/$profile/ipv4.lst" ;;
        *:ipv6) echo "$DEFAULT_LISTS_BASE_URL/profiles/$profile/ipv6.lst" ;;
    esac
}

profile_line_count() {
    f="$1"
    [ -f "$f" ] && wc -l < "$f" 2>/dev/null || echo 0
}

profile_size_kb() {
    f="$1"
    [ -f "$f" ] && du -k "$f" 2>/dev/null | awk '{print $1+0}' || echo 0
}

list_available_profiles() {
    echo full
    if [ -d "$SCRIPT_DIR/lists/profiles" ]; then
        for d in "$SCRIPT_DIR"/lists/profiles/*; do
            [ -d "$d" ] || continue
            name=$(basename "$d")
            [ -f "$d/domains.lst" ] || [ -f "$d/ipv4.lst" ] || continue
            echo "$name"
        done
    fi | sort -u | sed '/^full$/d'
}

choose_list_profile() {
    # Update mode must not ask and must not overwrite custom list URLs.
    if [ "$1" = "update" ]; then
        if [ -f /etc/routewolf/user.conf ]; then
            . /etc/routewolf/user.conf 2>/dev/null || true
            LIST_PROFILE=${LIST_PROFILE:-custom}
            IPV6_SUPPORT=${IPV6_SUPPORT:-0}
            if is_ru; then
                echo "Сохраняю выбранный профиль списков: $LIST_PROFILE"
                [ -n "$DOMAINS_URL" ] && echo "Список доменов: включён" || echo "Список доменов: выключен"
                [ -n "$IPV4_URL" ] && echo "IPv4 CIDR: включён" || echo "IPv4 CIDR: выключен"
                [ "$IPV6_SUPPORT" = "1" ] && echo "IPv6 CIDR: включён" || echo "IPv6 CIDR: выключен"
            else
                echo "Keeping configured list profile: $LIST_PROFILE"
                [ -n "$DOMAINS_URL" ] && echo "Domain list: enabled" || echo "Domain list: disabled"
                [ -n "$IPV4_URL" ] && echo "IPv4 CIDR: enabled" || echo "IPv4 CIDR: disabled"
                [ "$IPV6_SUPPORT" = "1" ] && echo "IPv6 CIDR: enabled" || echo "IPv6 CIDR: disabled"
            fi
            return 0
        fi
        LIST_PROFILE="full"
        DOMAINS_URL="$DEFAULT_DOMAIN_LIST_URL"
        IPV4_URL="$DEFAULT_IPV4_LIST_URL"
        IPV6_SUPPORT="${DEFAULT_IPV6_SUPPORT:-0}"
        [ "$IPV6_SUPPORT" = "1" ] && IPV6_URL="$DEFAULT_IPV6_LIST_URL" || IPV6_URL=""
        msg "No previous list config found; using full defaults" "Старый конфиг списков не найден; использую full"
        return 0
    fi

    ui_header "$(prompt "Router resources" "Ресурсы роутера")"
    router_resource_summary

    ui_header "$(prompt "Select route list profile" "Выбор профиля списков маршрутизации")"

    : > /tmp/routewolf-profiles
    idx=1
    for profile in $(list_available_profiles); do
        dfile=$(profile_local_file "$profile" domains)
        ifile=$(profile_local_file "$profile" ipv4)
        dlines=$(profile_line_count "$dfile")
        ilines=$(profile_line_count "$ifile")
        dk=$(profile_size_kb "$dfile")
        ik=$(profile_size_kb "$ifile")
        echo "$profile" >> /tmp/routewolf-profiles
        case "$profile" in
            full) label="$(prompt "full" "полный")" ;;
            lite|white|whitelist) label="lite/white ($(prompt "light" "облегчённый"))" ;;
            *) label="$profile" ;;
        esac
        if is_ru; then
            printf "%s) %s  домены=%s, ipv4=%s, размер≈%sKB\n" "$idx" "$label" "$dlines" "$ilines" "$((dk+ik))"
        else
            printf "%s) %s  domains=%s, ipv4=%s, size≈%sKB\n" "$idx" "$label" "$dlines" "$ilines" "$((dk+ik))"
        fi
        idx=$((idx+1))
    done
    echo "c) $(prompt "Custom URLs" "Свои URL списков")"
    echo ""
    msg "$([ "$RAM_TOTAL_MB" -lt 80 ] && echo "Weak router detected: lite/white profile is recommended." || echo "Full profile is OK for normal routers.")" "$([ "$RAM_TOTAL_MB" -lt 80 ] && echo "Слабый роутер: рекомендуется lite/white профиль." || echo "Для обычных роутеров можно full профиль.")"
    msg "Custom lists may be plain domains/CIDR. RouteWolf converts them automatically." "Свои списки могут быть обычными доменами/CIDR. RouteWolf сам конвертирует их в нужный формат."

    while true; do
        printf "%s" "$(prompt "Choice [1]: " "Выбор [1]: ")"
        read -r LIST_CHOICE
        LIST_CHOICE=${LIST_CHOICE:-1}
        case "$LIST_CHOICE" in
            c|C)
                LIST_PROFILE="custom"
                printf "%s" "$(prompt "Domain list URL (plain domains or dnsmasq/nftset): " "URL списка доменов (обычные домены или dnsmasq/nftset): ")"
                read -r DOMAINS_URL
                printf "%s" "$(prompt "IPv4 CIDR list URL [empty to disable]: " "URL IPv4 CIDR списка [пусто = выключить]: ")"
                read -r IPV4_URL
                IPV6_SUPPORT="0"; IPV6_URL=""
                break
            ;;
            *[!0-9]*|'') msgc "$C_RED" "Wrong choice." "Неверный выбор." ;;
            *)
                LIST_PROFILE=$(sed -n "${LIST_CHOICE}p" /tmp/routewolf-profiles)
                [ -n "$LIST_PROFILE" ] || { msgc "$C_RED" "Wrong choice." "Неверный выбор."; continue; }
                DOMAINS_URL=$(profile_url "$LIST_PROFILE" domains)
                IPV4_URL=$(profile_url "$LIST_PROFILE" ipv4)
                IPV6_SUPPORT="${DEFAULT_IPV6_SUPPORT:-0}"
                if [ "$IPV6_SUPPORT" = "1" ]; then IPV6_URL=$(profile_url "$LIST_PROFILE" ipv6); else IPV6_URL=""; fi
                break
            ;;
        esac
    done

    echo ""
    msgc "$C_GREEN" "Selected profile: $LIST_PROFILE" "Выбран профиль списков: $LIST_PROFILE"
    if is_ru; then
        [ -n "$DOMAINS_URL" ] && echo "Список доменов: включён" || echo "Список доменов: выключен"
        [ -n "$IPV4_URL" ] && echo "IPv4 CIDR: включён" || echo "IPv4 CIDR: выключен"
        [ "$IPV6_SUPPORT" = "1" ] && echo "IPv6 CIDR: включён" || echo "IPv6 CIDR: выключен"
    else
        [ -n "$DOMAINS_URL" ] && echo "Domain list: enabled" || echo "Domain list: disabled"
        [ -n "$IPV4_URL" ] && echo "IPv4 CIDR: enabled" || echo "IPv4 CIDR: disabled"
        [ "$IPV6_SUPPORT" = "1" ] && echo "IPv6 CIDR: enabled" || echo "IPv6 CIDR: disabled"
    fi
}
read_multiline_config() {
    tmp_file="$1"
    : > "$tmp_file"
    msgc "$C_CYAN" "Paste full WireGuard/AmneziaWG config. End with a single line: END" "Вставьте полный конфиг WireGuard/AmneziaWG. Завершите отдельной строкой: END"
    while IFS= read -r line; do
        [ "$line" = "END" ] && break
        printf '%s
' "$line" >> "$tmp_file"
    done
}

read_multiline_openvpn_config() {
    tmp_file="$1"
    : > "$tmp_file"
    msgc "$C_CYAN" "Paste full OpenVPN .ovpn config. End with a single line: END" "Вставьте полный OpenVPN .ovpn конфиг. Завершите отдельной строкой: END"
    msg "If your .ovpn references external files (ca.crt, client.key, etc.), use inline blocks or add those files manually." "Если .ovpn ссылается на внешние файлы (ca.crt, client.key и т.д.), используйте inline-блоки или добавьте файлы вручную."
    while IFS= read -r line; do
        [ "$line" = "END" ] && break
        printf '%s\n' "$line" >> "$tmp_file"
    done
}

ovpn_detect_dev() {
    cfg="$1"
    dev=$(awk '
        /^[[:space:]]*#/ || /^[[:space:]]*;/ { next }
        tolower($1)=="dev" { print $2; exit }
    ' "$cfg" 2>/dev/null)
    dev=${dev:-tun0}
    [ "$dev" = "tun" ] && dev="tun0"
    echo "$dev"
}

ovpn_detect_gateway() {
    # OpenVPN TUN often needs an explicit next-hop gateway in table vpn.
    # Keep this cheap: no probes, no downloads. Prefer server-pushed /1 route,
    # then connected tun subnet + first host. This handles reconnects where the
    # server moves the client from 10.28.0.x/22 to 10.28.4.x/22, etc.
    dev="$1"
    [ -n "$dev" ] || dev="tun0"

    ip route show 0.0.0.0/1 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0
    ip route show 128.0.0.0/1 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0
    ip route show default 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0

    # Connected route is already normalized by the kernel, for example:
    # 10.28.4.0/22 dev tun0 scope link src 10.28.4.5
    ip -4 route show dev "$dev" scope link 2>/dev/null | awk 'NR==1 {split($1,n,"/"); split(n[1],o,"."); if (o[1] != "" && o[2] != "" && o[3] != "") {print o[1]"."o[2]"."o[3]"."(o[4]+1); exit}}' | grep -m1 . && return 0

    # Last fallback: same /24-ish subnet, .1.
    ip -4 addr show dev "$dev" 2>/dev/null | awk '/ inet / {split($2,a,"/"); split(a[1],o,"."); if (o[1] != "" && o[2] != "" && o[3] != "") {print o[1]"."o[2]"."o[3]".1"; exit}}'
}

# Installer-side copies. The /usr/sbin/rw copies below live inside a quoted
# heredoc ('EOF') that is only ever written to disk as text for a separate
# runtime script - they are not visible to this installer process. Both
# copies must be kept in sync; this is the same pattern already used for the
# gateway-detection awk fix, which exists in both places for the same reason.
dco_kmod_loaded() {
    lsmod 2>/dev/null | grep -qE '^ovpn_dco'
}

install_dco_if_possible() {
    if command -v opkg >/dev/null 2>&1; then
        if ! opkg list-installed 2>/dev/null | grep -qE '^kmod-ovpn-dco(-v2)? '; then
            opkg update >/dev/null 2>&1 || true
            opkg install kmod-ovpn-dco-v2 >/dev/null 2>&1 || opkg install kmod-ovpn-dco >/dev/null 2>&1 || true
        fi
    elif command -v apk >/dev/null 2>&1; then
        if ! apk list -I 2>/dev/null | grep -qE 'ovpn-dco'; then
            apk update >/dev/null 2>&1 || true
            apk add kmod-ovpn-dco-v2 >/dev/null 2>&1 || apk add kmod-ovpn-dco >/dev/null 2>&1 || true
        fi
    fi
    dco_kmod_loaded && return 0
    modprobe ovpn-dco-v2 >/dev/null 2>&1
    modprobe ovpn-dco >/dev/null 2>&1
    dco_kmod_loaded
}

# Asks the user once whether to enable DCO for THIS OpenVPN tunnel. Default
# is "no": a confirmed upstream kernel-module bug (key rotation / reneg-sec)
# can silently drop the tunnel's IPv4 address hours into a session on some
# kmod-ovpn-dco-v2 builds. Works fine for many OpenWrt+OpenVPN setups; broken
# on at least one tested router+server combo (see dmesg signature below).
# Sets DCO_USER_CHOICE to "on" or "off". "back"/"?"/"назад" is treated as
# "off" - there is no earlier menu step to return to at this exact point.
ask_dco_choice() {
    DCO_USER_CHOICE="off"
    echo ""
    msg "OpenVPN DCO moves encryption into the kernel - faster than the default path." \
        "OpenVPN DCO переносит шифрование в ядро - быстрее, чем путь по умолчанию."
    msg "Known issue: on some kmod-ovpn-dco-v2 builds the tunnel silently loses its IP" \
        "Известная проблема: на части сборок kmod-ovpn-dco-v2 туннель тихо теряет IP"
    msg "hours into a session (key rotation bug). Works fine on many setups, broken on" \
        "через несколько часов работы (баг ротации ключа). У многих работает нормально,"
    msg "others. If it breaks for you later: dmesg | grep 'primary key slot', then: rw dco off" \
        "у части сломано. Если сломается позже: dmesg | grep 'primary key slot', затем: rw dco off"
    if ask_yes_no_global "$(prompt "Enable DCO" "Включить DCO")" "n"; then
        DCO_USER_CHOICE="on"
    fi
}

ovpn_harden_route_only_config() {
    cfg="$1"
    [ -f "$cfg" ] || return 1
    # Keep OpenVPN from installing its own default route. RouteWolf routes
    # only marked traffic through the separate vpn table.
    sed -i '/# RouteWolf begin/,/# RouteWolf end/d' "$cfg" 2>/dev/null || true

    # DCO: whatever the user chose in ask_dco_choice(), defaulting to off if
    # that was never called (defensive - matches ${IPV6_SUPPORT:-0} style
    # elsewhere in this installer). Even an explicit "on" choice still goes
    # through install_dco_if_possible() - modprobe/lsmod verified - because
    # "user wants it" does not make an unloadable kmod loadable. Verified
    # loading is necessary; it is NOT sufficient (see the known rekey bug
    # above), which is exactly why this is an informed opt-in, not a default.
    if [ "${DCO_USER_CHOICE:-off}" = "on" ] && install_dco_if_possible; then
        dco_line="# DCO enabled by user choice - kernel module verified loaded."
    else
        dco_line="disable-dco"
    fi

    cat >> "$cfg" <<CFG

# RouteWolf begin
# Do not let OpenVPN take the whole router internet.
# RouteWolf uses fwmark 0x1 + table vpn instead.
route-nopull
pull-filter ignore "redirect-gateway"
pull-filter ignore "redirect-private"
pull-filter ignore "route 0.0.0.0"
pull-filter ignore "route 128.0.0.0"
pull-filter ignore "dhcp-option DNS"
pull-filter ignore "block-outside-dns"
$dco_line
# RouteWolf end
CFG
}


install_openvpn_packages() {
    msgc "$C_BLUE" "Checking OpenVPN packages" "Проверка пакетов OpenVPN"

    if pkg_is_installed openvpn-openssl || command -v openvpn >/dev/null 2>&1; then
        msgc "$C_GREEN" "OpenVPN is already installed" "OpenVPN уже установлен"
    else
        msg "Installing openvpn-openssl" "Установка openvpn-openssl"
        pkg_install openvpn-openssl || {
            msgc "$C_RED" "OpenVPN installation failed. Check package repository, DNS and router date/time." "Не удалось установить OpenVPN. Проверьте репозиторий пакетов, DNS и дату/время роутера."
            return 1
        }
    fi

    if pkg_is_installed luci-app-openvpn; then
        msgc "$C_GREEN" "LuCI OpenVPN app is already installed" "LuCI OpenVPN уже установлен"
    else
        msg "Installing optional luci-app-openvpn" "Установка дополнительного luci-app-openvpn"
        pkg_install luci-app-openvpn >/dev/null 2>&1 ||             msgc "$C_YELLOW" "luci-app-openvpn was not installed. This is not critical for CLI/paste mode." "luci-app-openvpn не установлен. Это не критично для режима вставки/CLI."
    fi

    # DCO is optional. Prefer the newer v2 package when it exists in this OpenWrt build;
    # otherwise try the older kmod-ovpn-dco. Do not fail OpenVPN setup if DCO is unavailable.
    if pkg_is_installed kmod-ovpn-dco-v2; then
        msgc "$C_GREEN" "OpenVPN DCO v2 kernel module is already installed" "Модуль OpenVPN DCO v2 уже установлен"
    elif pkg_is_installed kmod-ovpn-dco; then
        msgc "$C_GREEN" "OpenVPN DCO kernel module is already installed" "Модуль OpenVPN DCO уже установлен"
    else
        msg "Installing optional kmod-ovpn-dco-v2" "Установка дополнительного kmod-ovpn-dco-v2"
        if pkg_install kmod-ovpn-dco-v2 >/dev/null 2>&1; then
            msgc "$C_GREEN" "OpenVPN DCO v2 installed" "OpenVPN DCO v2 установлен"
        else
            msgc "$C_YELLOW" "kmod-ovpn-dco-v2 is unavailable; trying kmod-ovpn-dco" "kmod-ovpn-dco-v2 недоступен; пробую kmod-ovpn-dco"
            if pkg_install kmod-ovpn-dco >/dev/null 2>&1; then
                msgc "$C_GREEN" "OpenVPN DCO installed" "OpenVPN DCO установлен"
            else
                msgc "$C_YELLOW" "OpenVPN DCO is unavailable or failed to install. OpenVPN will continue in normal userspace mode." "OpenVPN DCO недоступен или не установился. OpenVPN продолжит работу в обычном userspace-режиме."
            fi
        fi
    fi

    # Optional helper for certificate work/server configs. Skip silently if already present.
    if pkg_is_installed openvpn-easy-rsa; then
        msgc "$C_GREEN" "openvpn-easy-rsa is already installed" "openvpn-easy-rsa уже установлен"
    else
        msg "Installing optional openvpn-easy-rsa" "Установка дополнительного openvpn-easy-rsa"
        pkg_install openvpn-easy-rsa >/dev/null 2>&1 ||             msgc "$C_YELLOW" "openvpn-easy-rsa was not installed. This is not critical for client routing." "openvpn-easy-rsa не установлен. Это не критично для клиентской маршрутизации."
    fi

    return 0
}

ovpn_remove_full_tunnel_routes() {
    dev="$1"
    [ -n "$dev" ] || dev="tun0"
    ip route show 2>/dev/null | grep -E "^(0\.0\.0\.0/1|128\.0\.0\.0/1).* dev ${dev}( |$)" | while IFS= read -r route_line; do
        ip route del $route_line >/dev/null 2>&1 || true
    done
}

ovpn_find_config_for_dev() {
    dev="$1"
    tmp="/tmp/routewolf-openvpn-configs"
    : > "$tmp"

    uci show openvpn 2>/dev/null | sed -n "s/.*\.config='\([^']*\)'.*/\1/p" >> "$tmp"
    ls /etc/openvpn/*.ovpn /etc/openvpn/*.conf 2>/dev/null >> "$tmp"

    cfg_match=""
    sort -u "$tmp" 2>/dev/null | while IFS= read -r cfg; do
        [ -f "$cfg" ] || continue
        awk -v dev="$dev" '
            /^[[:space:]]*#/ || /^[[:space:]]*;/ { next }
            tolower($1)=="dev" && ($2==dev || ($2=="tun" && dev ~ /^tun/)) { found=1 }
            END { exit found ? 0 : 1 }
        ' "$cfg" >/dev/null 2>&1 && { echo "$cfg"; exit 0; }
    done | head -n 1 > "$tmp.match"
    cfg_match=$(cat "$tmp.match" 2>/dev/null)
    if [ -n "$cfg_match" ]; then
        rm -f "$tmp" "$tmp.match"
        echo "$cfg_match"
        return 0
    fi

    # If no exact dev match, use the only available OpenVPN config if there is exactly one.
    count=$(sort -u "$tmp" 2>/dev/null | while IFS= read -r cfg; do [ -f "$cfg" ] && echo "$cfg"; done | wc -l)
    if [ "$count" = "1" ]; then
        sort -u "$tmp" 2>/dev/null | while IFS= read -r cfg; do [ -f "$cfg" ] && echo "$cfg"; done | head -n 1
    fi
    rm -f "$tmp" "$tmp.match"
}

ovpn_prepare_route_only_existing() {
    dev="$1"
    [ -n "$dev" ] || dev="tun0"
    cfg=$(ovpn_find_config_for_dev "$dev")
    if [ -n "$cfg" ] && [ -f "$cfg" ]; then
        msg "Patching OpenVPN config for route-only mode: $cfg" "Исправляю OpenVPN-конфиг для точечной маршрутизации: $cfg"
        ask_dco_choice
        ovpn_harden_route_only_config "$cfg"
    else
        msgc "$C_YELLOW" "OpenVPN config file was not detected automatically. Full-tunnel routes will be removed at runtime, but it is better to add route-nopull to the .ovpn config." "OpenVPN-конфиг не определён автоматически. Full-tunnel маршруты будут удалены во время работы, но лучше добавить route-nopull в .ovpn конфиг."
    fi

    # Restart OpenVPN only after config patch. Capture pushed gateway before removing /1 routes.
    /etc/init.d/openvpn enable >/dev/null 2>&1 || true
    /etc/init.d/openvpn restart >/dev/null 2>&1 || true
    sleep 8
    OVPN_ROUTE_GW="$(ovpn_detect_gateway "$dev" | head -n 1)"
    [ -n "$OVPN_ROUTE_GW" ] && msg "OpenVPN route gateway: $OVPN_ROUTE_GW" "Шлюз маршрута OpenVPN: $OVPN_ROUTE_GW"
    ovpn_remove_full_tunnel_routes "$dev"
}


configure_openvpn_from_paste() {
    msgc "$C_GREEN" "Configure OpenVPN from pasted .ovpn" "Настройка OpenVPN из вставленного .ovpn"
    install_openvpn_packages || return 1

    mkdir -p /etc/openvpn
    OVPN_TMP="/tmp/routewolf-client.ovpn"
    OVPN_CFG="/etc/openvpn/routewolf.ovpn"
    read_multiline_openvpn_config "$OVPN_TMP"

    if grep -qi '^[[:space:]]*dev[[:space:]]\+tap' "$OVPN_TMP"; then
        msgc "$C_RED" "TAP configs are not supported. Use a TUN OpenVPN config." "TAP-конфиги не поддерживаются. Используйте OpenVPN TUN-конфиг."
        rm -f "$OVPN_TMP"
        return 1
    fi

    cp "$OVPN_TMP" "$OVPN_CFG"
    rm -f "$OVPN_TMP"
    ask_dco_choice
    ovpn_harden_route_only_config "$OVPN_CFG"

    OVPN_ROUTE_DEV=$(ovpn_detect_dev "$OVPN_CFG")
    [ -n "$OVPN_ROUTE_DEV" ] || OVPN_ROUTE_DEV="tun0"

    uci -q delete openvpn.routewolf
    uci -q delete openvpn.routing_openwrt
    uci set openvpn.routewolf='openvpn'
    uci set openvpn.routewolf.enabled='1'
    uci set openvpn.routewolf.config="$OVPN_CFG"
    uci commit openvpn

    uci -q delete network.ovpn0
    uci -q delete sing-box.main
    uci set network.OpenVPN='interface'
    uci set network.OpenVPN.proto='none'
    uci set network.OpenVPN.device="$OVPN_ROUTE_DEV"
    uci commit network

    /etc/init.d/openvpn enable >/dev/null 2>&1 || true
    /etc/init.d/openvpn restart >/dev/null 2>&1 || true
    sleep 8
    OVPN_ROUTE_GW="$(ovpn_detect_gateway "$OVPN_ROUTE_DEV" | head -n 1)"
    [ -n "$OVPN_ROUTE_GW" ] && msg "OpenVPN route gateway: $OVPN_ROUTE_GW" "Шлюз маршрута OpenVPN: $OVPN_ROUTE_GW"
    ovpn_remove_full_tunnel_routes "$OVPN_ROUTE_DEV"

    msg "OpenVPN config saved to $OVPN_CFG" "OpenVPN-конфиг сохранён в $OVPN_CFG"
    msg "OpenVPN route device: $OVPN_ROUTE_DEV" "Интерфейс маршрутизации OpenVPN: $OVPN_ROUTE_DEV"
    TUNNEL="ovpn"
    route_vpn
    return 0
}

detect_openvpn_candidates() {
    {
        # Real kernel devices: tun0, tun1... Do not list plain "tun".
        ip -o link show 2>/dev/null | awk -F': ' '$2 ~ /^tun[0-9]+$/ { print $2 }'

        # OpenWrt network interfaces bound to tun devices.
        uci show network 2>/dev/null | sed -n "s/^network\.[^.]*\.device='\(tun[0-9][^']*\)'.*/\1/p"

        # OpenVPN configs may contain "dev tun". That is a type, not a device;
        # route through tun0 unless a real tun device is already visible.
        uci show openvpn 2>/dev/null | sed -n "s/.*\.config='\([^']*\)'.*/\1/p" | while read -r _cfg; do
            [ -f "$_cfg" ] || continue
            _dev=$(awk '
                /^[[:space:]]*#/ || /^[[:space:]]*;/ { next }
                tolower($1)=="dev" { print $2; exit }
            ' "$_cfg" 2>/dev/null)
            case "$_dev" in
                tun[0-9]*) echo "$_dev" ;;
                tun|'')
                    if ip -o link show 2>/dev/null | awk -F': ' '$2 ~ /^tun[0-9]+$/ {print $2; exit}' | grep -q .; then
                        ip -o link show 2>/dev/null | awk -F': ' '$2 ~ /^tun[0-9]+$/ {print $2; exit}'
                    else
                        echo "tun0"
                    fi
                ;;
            esac
        done
    } | sed '/^$/d' | sed '/^tun$/d' | sort -u
}

configure_openvpn_existing() {
    msgc "$C_GREEN" "Use an existing OpenVPN tunnel" "Использовать существующий OpenVPN-туннель"
    install_openvpn_packages || return 1
    msg "Create and start OpenVPN in LuCI first. Then return here and choose Check again." "Сначала создайте и запустите OpenVPN в LuCI. Затем вернитесь сюда и выберите Проверить ещё раз."

    while true; do
        OVPN_CANDIDATES="$(detect_openvpn_candidates)"
        if [ -z "$OVPN_CANDIDATES" ]; then
            msgc "$C_RED" "OpenVPN tunnel was not found." "OpenVPN-туннель не найден."
            echo "1) $(prompt "Check again" "Проверить ещё раз")"
            echo "2) $(prompt "Cancel" "Отмена")"
            printf "%s" "$(prompt "Choice [1]: " "Выбор [1]: ")"
            read -r OVPN_WAIT_CHOICE
            OVPN_WAIT_CHOICE=${OVPN_WAIT_CHOICE:-1}
            case "$OVPN_WAIT_CHOICE" in
                1) continue ;;
                2) return 1 ;;
                *) continue ;;
            esac
        fi

        msg "Detected OpenVPN tun devices/configs:" "Найденные OpenVPN tun-интерфейсы/конфиги:"
        i=1
        : > /tmp/routewolf-ovpn-candidates
        echo "$OVPN_CANDIDATES" | while read -r dev; do
            echo "$dev" >> /tmp/routewolf-ovpn-candidates
            echo "$i) $dev"
            i=$((i+1))
        done
        echo "r) $(prompt "Check again" "Проверить ещё раз")"
        echo "m) $(prompt "Enter device manually" "Ввести интерфейс вручную")"
        echo "c) $(prompt "Cancel" "Отмена")"
        printf "%s" "$(prompt "Choice [1]: " "Выбор [1]: ")"
        read -r OVPN_CHOICE
        OVPN_CHOICE=${OVPN_CHOICE:-1}
        case "$OVPN_CHOICE" in
            r|R) continue ;;
            c|C) return 1 ;;
            m|M)
                printf "%s" "$(prompt "Enter OpenVPN tun device [tun0]: " "Введите OpenVPN tun-интерфейс [tun0]: ")"
                read -r OVPN_ROUTE_DEV
                OVPN_ROUTE_DEV=${OVPN_ROUTE_DEV:-tun0}
                ;;
            *[!0-9]*|'')
                msgc "$C_RED" "Wrong choice." "Неверный выбор."
                continue
                ;;
            *)
                OVPN_ROUTE_DEV=$(sed -n "${OVPN_CHOICE}p" /tmp/routewolf-ovpn-candidates)
                [ -n "$OVPN_ROUTE_DEV" ] || { msgc "$C_RED" "Wrong choice." "Неверный выбор."; continue; }
                ;;
        esac

        if ! ip link show "$OVPN_ROUTE_DEV" >/dev/null 2>&1; then
            msgc "$C_YELLOW" "Device is in config but not currently up. Routing will be configured, but OpenVPN must be started." "Интерфейс есть в конфиге, но сейчас не поднят. Маршрутизация будет настроена, но OpenVPN нужно запустить."
        fi

        # Manual OpenVPN mode must not create another duplicate interface (old ovpn0).
        # Create/update only a visible LuCI interface named OpenVPN and attach it to tun0/tun1.
        uci -q delete network.ovpn0
        uci set network.OpenVPN='interface'
        uci set network.OpenVPN.proto='none'
        uci set network.OpenVPN.device="$OVPN_ROUTE_DEV"
        uci commit network >/dev/null 2>&1 || true
        ovpn_prepare_route_only_existing "$OVPN_ROUTE_DEV"
        TUNNEL="ovpn"
        route_vpn
        return 0
    done
}

configure_openvpn_menu() {
    msgc "$C_BLUE" "OpenVPN setup" "Настройка OpenVPN"
    echo "1) $(prompt "Paste full .ovpn config now" "Вставить полный .ovpn конфиг сейчас")"
    echo "2) $(prompt "I already created OpenVPN manually" "Я уже создал OpenVPN вручную")"
    echo "3) $(prompt "Cancel" "Отмена")"
    while true; do
        printf "%s" "$(prompt "Choice [1]: " "Выбор [1]: ")"
        read -r OVPN_MODE
        OVPN_MODE=${OVPN_MODE:-1}
        case "$OVPN_MODE" in
            1) configure_openvpn_from_paste && return 0; return 1 ;;
            2) configure_openvpn_existing && return 0; return 1 ;;
            3) return 1 ;;
            *) msgc "$C_RED" "Choose 1, 2 or 3." "Выберите 1, 2 или 3." ;;
        esac
    done
}

check_singbox_requirements() {
    require_proxy_ram || return 1
    # Use the writable filesystem and live headroom, including reclaimable cache.
    DISK_FREE_KB=$(df -k / | awk 'END {print $4+0}')
    RAM_AVAILABLE_KB=$(awk '/^MemAvailable:/ {print $2+0}' /proc/meminfo)
    RAM_SYSTEM_KB=$(awk '/^MemTotal:/ {print $2+0}' /proc/meminfo)
    RAM_PHYSICAL_KB=$(awk '$2==":" && $3=="System" && $4=="RAM" {
        split($1,r,"-"); n+=("0x" r[2])+1-("0x" r[1])
    } END {printf "%.0f",n/1024}' /proc/iomem 2>/dev/null || echo 0)
    sb_min_free=40960
    if command -v sing-box >/dev/null 2>&1; then sb_min_free=12288; fi
    sb_error=
    if [ "${RAM_PHYSICAL_KB:-0}" -lt 131072 ] && [ "${RAM_SYSTEM_KB:-0}" -lt 112640 ]; then
        sb_error=singbox-ram
    elif [ "${RAM_AVAILABLE_KB:-0}" -lt 16384 ]; then
        sb_error=singbox-available
    elif [ "${DISK_FREE_KB:-0}" -lt "$sb_min_free" ]; then
        sb_error=singbox-install-space
        [ "$sb_min_free" != 12288 ] || sb_error=singbox-space
    fi
    if [ -n "$sb_error" ]; then
        msgc "$C_RED" "Insufficient resources ($sb_error). Available RAM ${RAM_AVAILABLE_KB:-0} KiB, storage ${DISK_FREE_KB:-0} KiB." \
            "Недостаточно ресурсов ($sb_error). Доступно ОЗУ ${RAM_AVAILABLE_KB:-0} КиБ из ${RAM_SYSTEM_KB:-0}, нужно 16384 КиБ. Свободно во flash ${DISK_FREE_KB:-0} КиБ, нужно $sb_min_free КиБ."
        return 1
    fi
    return 0
}

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

singbox_parse_vless_url() {
    uri="$1"
    case "$uri" in
        vless://*) ;;
        *) return 1 ;;
    esac

    main="${uri#vless://}"
    main="${main%%\?*}"
    main="${main%%#*}"
    SING_UUID="${main%@*}"
    server_port="${main#*@}"
    SING_SERVER="${server_port%%:*}"
    SING_PORT="${server_port##*:}"

    query="${uri#*\?}"
    [ "$query" = "$uri" ] && query=""
    query="${query%%#*}"

    SING_FLOW=""
    SING_FP="chrome"
    SING_PBK=""
    SING_SECURITY=""
    SING_SID=""
    SING_SNI=""
    SING_SPX=""
    SING_TYPE="tcp"

    OLD_IFS="$IFS"
    IFS='&'
    for pair in $query; do
        key="${pair%%=*}"
        val="${pair#*=}"
        val=$(url_decode_sed "$val")
        case "$key" in
            flow) SING_FLOW="$val" ;;
            fp) SING_FP="$val" ;;
            pbk) SING_PBK="$val" ;;
            security) SING_SECURITY="$val" ;;
            sid) SING_SID="$val" ;;
            sni) SING_SNI="$val" ;;
            spx) SING_SPX="$val" ;;
            type) SING_TYPE="$val" ;;
        esac
    done
    IFS="$OLD_IFS"

    [ -n "$SING_UUID" ] && [ -n "$SING_SERVER" ] && [ -n "$SING_PORT" ] || return 1
    case "$SING_PORT" in *[!0-9]*|'') return 1 ;; esac
    return 0
}

singbox_mask_secret() {
    v="$1"
    case "$v" in
        vless://*) echo "vless://***" ;;
        http://*|https://*) printf '%s\n' "$v" | sed 's#\(https\{0,1\}://[^/]*/\).*#\1***#' ;;
        *) echo "***" ;;
    esac
}

singbox_shell_quote() {
    # Escape a value so it can be stored inside single quotes in a sourced shell config.
    printf "%s" "$1" | sed "s/'/'\\\\''/g"
}

singbox_extract_vless_from_file() {
    f="$1"
    [ -s "$f" ] || return 1
    tr ' \r\t' '\n' < "$f" 2>/dev/null | grep -ao 'vless://[^"<>[:space:]]*' | head -n 1 | sed 's/[",]$//' | grep -m1 '^vless://' && return 0
    return 1
}

singbox_json_value() {
    txt="$1"; key="$2"
    printf '%s' "$txt" | sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

singbox_json_number() {
    txt="$1"; key="$2"
    printf '%s' "$txt" | sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1
}

singbox_parse_json_profile() {
    f="$1"
    [ -s "$f" ] || return 1
    one="$(tr -d '\n\r' < "$f" 2>/dev/null)"
    echo "$one" | grep -q '"type"[[:space:]]*:[[:space:]]*"vless"' || return 1

    # Try to isolate the first VLESS outbound object. This is intentionally small and BusyBox-friendly.
    obj="$(printf '%s' "$one" | sed 's/},{/}\n{/g' | grep '"type"[[:space:]]*:[[:space:]]*"vless"' | head -n 1)"
    [ -n "$obj" ] || obj="$one"

    SING_UUID="$(singbox_json_value "$obj" uuid)"
    SING_SERVER="$(singbox_json_value "$obj" server)"
    SING_PORT="$(singbox_json_number "$obj" server_port)"
    SING_FLOW="$(singbox_json_value "$obj" flow)"
    SING_SNI="$(singbox_json_value "$obj" server_name)"
    SING_FP="$(singbox_json_value "$obj" fingerprint)"; [ -n "$SING_FP" ] || SING_FP="chrome"
    SING_PBK="$(singbox_json_value "$obj" public_key)"
    SING_SID="$(singbox_json_value "$obj" short_id)"
    SING_SPX="$(singbox_json_value "$obj" spider_x)"
    SING_SECURITY="reality"
    SING_TYPE="tcp"

    [ -n "$SING_UUID" ] && [ -n "$SING_SERVER" ] && [ -n "$SING_PORT" ] && [ -n "$SING_PBK" ] && [ -n "$SING_SNI" ] || return 1
    return 0
}

singbox_resolve_source() {
    # Input may be:
    #   1) ordinary/static vless:// link
    #   2) subscription URL containing plain vless:// links
    #   3) base64 subscription URL
    #   4) JSON URL containing either vless:// or a sing-box VLESS outbound
    src="$1"
    tmp="/tmp/routewolf-singbox-source.txt"
    dec="/tmp/routewolf-singbox-source.decoded"
    rm -f "$tmp" "$dec"

    case "$src" in
        vless://*) singbox_parse_vless_url "$src" && return 0; return 1 ;;
        http://*|https://*) download_url_to_file "$src" "$tmp" || return 1 ;;
        /*) [ -f "$src" ] && cp "$src" "$tmp" || return 1 ;;
        *) return 1 ;;
    esac

    link="$(singbox_extract_vless_from_file "$tmp" 2>/dev/null | head -n 1)"
    if [ -n "$link" ] && singbox_parse_vless_url "$link"; then
        rm -f "$tmp" "$dec"
        return 0
    fi

    if singbox_parse_json_profile "$tmp"; then
        rm -f "$tmp" "$dec"
        return 0
    fi

    if command -v base64 >/dev/null 2>&1; then
        base64 -d "$tmp" > "$dec" 2>/dev/null || base64 -D "$tmp" > "$dec" 2>/dev/null || true
    elif command -v openssl >/dev/null 2>&1; then
        openssl base64 -d -in "$tmp" -out "$dec" 2>/dev/null || true
    fi

    if [ -s "$dec" ]; then
        link="$(singbox_extract_vless_from_file "$dec" 2>/dev/null | head -n 1)"
        if [ -n "$link" ] && singbox_parse_vless_url "$link"; then
            rm -f "$tmp" "$dec"
            return 0
        fi
        if singbox_parse_json_profile "$dec"; then
            rm -f "$tmp" "$dec"
            return 0
        fi
    fi

    rm -f "$tmp" "$dec"
    return 1
}

singbox_first_vless_from_subscription() {
    # Backward-compatible wrapper used by older code paths.
    src="$1"
    tmp="/tmp/routewolf-singbox-first.txt"
    rm -f "$tmp"
    download_url_to_file "$src" "$tmp" || return 1
    singbox_extract_vless_from_file "$tmp" | head -n 1
    rm -f "$tmp"
}

singbox_save_source() {
    kind="$1"; value="$2"; auto="$3"; minutes="${4:-60}"
    mkdir -p /etc/routewolf
    qvalue="$(singbox_shell_quote "$value")"
    cat > /etc/routewolf/singbox.conf <<EOF
SINGBOX_SOURCE_TYPE='$kind'
SINGBOX_SOURCE_VALUE='$qvalue'
SINGBOX_AUTO_UPDATE='$auto'
SINGBOX_UPDATE_MINUTES='$minutes'
SINGBOX_ROUTE_MODE='routewolf-safe'
EOF
    chmod 600 /etc/routewolf/singbox.conf 2>/dev/null || true
}

singbox_write_vless_config() {
    mkdir -p /etc/sing-box
    cfg="/etc/sing-box/config.json"

    uuid=$(json_escape "$SING_UUID")
    server=$(json_escape "$SING_SERVER")
    flow=$(json_escape "$SING_FLOW")
    sni=$(json_escape "$SING_SNI")
    fp=$(json_escape "${SING_FP:-chrome}")
    pbk=$(json_escape "$SING_PBK")
    sid=$(json_escape "$SING_SID")
    spx=$(json_escape "$SING_SPX")

    cat > "$cfg" <<EOF
{
  "log": {
    "level": "warn"
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "interface_name": "sbtun0",
      "address": ["172.19.0.1/30"],
      "mtu": 1280,
      "auto_route": false,
      "strict_route": false,
      "stack": "system"
    }
  ],
  "outbounds": [
    {
      "type": "vless",
      "tag": "proxy",
      "server": "$server",
      "server_port": $SING_PORT,
      "uuid": "$uuid",
      "flow": "$flow",
      "tls": {
        "enabled": true,
        "server_name": "$sni",
        "utls": {
          "enabled": true,
          "fingerprint": "$fp"
        },
        "reality": {
          "enabled": true,
          "public_key": "$pbk",
          "short_id": "$sid"
        }
      },
      "transport": {
        "type": "tcp"
      }
    },
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "auto_detect_interface": true,
    "final": "proxy"
  }
}
EOF
    chmod 600 "$cfg" 2>/dev/null || true
}

install_singbox_packages() {
    msgc "$C_BLUE" "Checking Sing-box/Outline requirements" "Проверка требований Sing-box/Outline"
    check_singbox_requirements "${1:-}" || return 1

    if pkg_is_installed sing-box-tiny || pkg_is_installed sing-box || command -v sing-box >/dev/null 2>&1; then
        msgc "$C_GREEN" "Sing-box engine is already installed" "Движок Sing-box уже установлен"
    else
        msg "Installing sing-box-tiny from the OpenWrt package feed" "Установка sing-box-tiny из репозитория OpenWrt"
        pkg_install sing-box-tiny || pkg_install sing-box || {
            msgc "$C_RED" \
                "Failed to install sing-box. Check the OpenWrt package repository and free flash space." \
                "Не удалось установить sing-box. Проверьте репозиторий OpenWrt и свободное место во flash."
            return 1
        }
    fi

    pkg_is_installed kmod-tun || pkg_install kmod-tun >/dev/null 2>&1 || true
    return 0
}

configure_singbox_service() {
    mkdir -p /etc/config /etc/sing-box

    if ! uci -q get sing-box.main >/dev/null 2>&1; then
        uci set sing-box.main='sing-box'
    fi
    uci set sing-box.main.enabled='1'
    uci set sing-box.main.user='root'
    uci set sing-box.main.conffile='/etc/sing-box/config.json'
    uci set sing-box.main.workdir='/usr/share/sing-box'
    uci commit sing-box 2>/dev/null || true

    if command -v sing-box >/dev/null 2>&1; then
        sing-box check -c /etc/sing-box/config.json >/tmp/routewolf-singbox-check.log 2>&1 || {
            msgc "$C_RED" "sing-box config check failed. See /tmp/routewolf-singbox-check.log" "Проверка sing-box конфига не прошла. Смотрите /tmp/routewolf-singbox-check.log"
            return 1
        }
    fi

    /etc/init.d/sing-box enable >/dev/null 2>&1 || true
    /etc/init.d/sing-box restart >/dev/null 2>&1 || /etc/init.d/sing-box start >/dev/null 2>&1 || {
        msgc "$C_RED" "sing-box service failed to start." "Сервис sing-box не запустился."
        return 1
    }

    i=0
    while [ "$i" -lt 20 ]; do
        ip link show sbtun0 >/dev/null 2>&1 && break
        sleep 1
        i=$((i+1))
    done

    if ! ip link show sbtun0 >/dev/null 2>&1; then
        msgc "$C_RED" "sbtun0 was not created. Sing-box is not ready; ordinary WAN internet is unchanged." "sbtun0 не создан. Sing-box не готов; обычный WAN интернет не изменён."
        return 1
    fi

    SINGBOX_ROUTE_DEV="sbtun0"
    TUNNEL="singbox"
    route_vpn
    return 0
}

configure_singbox_subscription() {
    [ -f "$SCRIPT_DIR/subscription/install.sh" ] || {
        msgc "$C_RED" "Run the installer from the complete RouteWolf archive." "Запустите установщик из полного архива RouteWolf."
        return 1
    }
    if [ -z "${ROUTEWOLF_SUB_STAGE:-}" ]; then
        ROUTEWOLF_SUB_STAGE=$(mktemp -d /tmp/routewolf-sub.XXXXXX) || return 1
        trap 'rm -rf "$ROUTEWOLF_SUB_STAGE"' EXIT
    fi
    printf "%s" "$(prompt "HTTPS subscription URL: " "HTTPS-ссылка подписки: ")"
    (
        umask 077
        if [ -t 0 ] && stty -echo 2>/dev/null; then
            trap 'stty echo 2>/dev/null || true; printf "\n"' EXIT
            trap 'exit 1' INT TERM HUP
        fi
        read -r SUB_SOURCE && [ -n "$SUB_SOURCE" ] &&
            printf '%s\n' "$SUB_SOURCE" > "$ROUTEWOLF_SUB_STAGE/source"
    ) || return 1
    if ! sh "$SCRIPT_DIR/subscription/install.sh" download "$ROUTEWOLF_SUB_STAGE"; then
        rm -f "$ROUTEWOLF_SUB_STAGE/source" "$ROUTEWOLF_SUB_STAGE/input"
        return 1
    fi
    SUB_FORMAT=$("$ROUTEWOLF_SUB_STAGE/subscription" format "$ROUTEWOLF_SUB_STAGE/input") || return 1
    install_singbox_packages subscription || return 1

    while true; do
        echo "1) $(prompt "Full: LAN internet via the first available server" "Full: интернет LAN через первый доступный сервер")"
        echo "2) $(prompt "RouteWolf: selected traffic from RouteWolf lists" "RouteWolf: выборочно по спискам проекта")"
        if [ "$SUB_FORMAT" = json ]; then
            echo "3) $(prompt "JSON: use routing rules from the subscription" "JSON: использовать правила маршрутизации подписки")"
        fi
        echo "0) $(prompt "Back" "Назад")"
        printf "%s" "$(prompt "Routing [1]: " "Маршрутизация [1]: ")"
        read -r SUB_CHOICE || return 1
        case "$SUB_CHOICE" in
            ''|1) SUB_MODE=full ;;
            2) SUB_MODE=routewolf ;;
            3) [ "$SUB_FORMAT" = json ] || continue; SUB_MODE=json ;;
            0) return 1 ;;
            *) continue ;;
        esac
        if sh "$SCRIPT_DIR/subscription/install.sh" prepare "$ROUTEWOLF_SUB_STAGE" "$SUB_MODE"; then
            break
        fi
        [ "$SUB_MODE" = json ] || return 1
        msgc "$C_YELLOW" "JSON routing could not be imported. Choose a different mode or go back." "Правила JSON перенести не удалось. Выберите другой режим или вернитесь назад."
    done
    rm -f "$ROUTEWOLF_SUB_STAGE/input"
    replace_tunnel_if_requested
    TUNNEL=singbox-subscription
    return 0
}

configure_singbox_menu() {
    msgc "$C_BLUE" "Sing-box setup" "Настройка Sing-box"
    echo "1) $(prompt "Ordinary VLESS Reality link (static)" "Обычная ссылка VLESS Reality (статичная)")"
    echo "2) $(prompt "Subscription/JSON URL (auto-update every hour)" "Ссылка подписки/JSON (автообновление каждый час)")"
    echo "3) $(prompt "Cancel" "Отмена")"
    while true; do
        printf "%s" "$(prompt "Choice [2]: " "Выбор [2]: ")"
        read -r SB_MODE || return 1
        SB_MODE=${SB_MODE:-2}
        case "$SB_MODE" in
            1)
                printf "%s" "$(prompt "Paste vless:// link: " "Вставьте vless:// ссылку: ")"
                read -r SB_SOURCE || return 1
                ;;
            2)
                configure_singbox_subscription && return 0
                continue
                ;;
            3) return 1 ;;
            *) msgc "$C_RED" "Choose 1, 2 or 3." "Выберите 1, 2 или 3."; continue ;;
        esac

        if ! singbox_resolve_source "$SB_SOURCE"; then
            msgc "$C_RED" "Could not read VLESS Reality from this link/URL. Supported: vless://, plain/base64 subscription, JSON containing VLESS." "Не удалось прочитать VLESS Reality из ссылки/URL. Поддерживается: vless://, обычная/base64 подписка, JSON с VLESS."
            continue
        fi

        if [ "$SING_SECURITY" != "reality" ]; then
            msgc "$C_RED" "Only VLESS Reality is supported in this lightweight Sing-box mode." "В облегчённом режиме Sing-box поддерживается только VLESS Reality."
            continue
        fi

        [ -n "$SING_PBK" ] && [ -n "$SING_SNI" ] || {
            msgc "$C_RED" "Reality public key or SNI is missing." "Нет Reality public key или SNI."
            continue
        }

        msg "Source accepted: $(singbox_mask_secret "$SB_SOURCE")" "Источник принят: $(singbox_mask_secret "$SB_SOURCE")"
        install_singbox_packages || return 1
        replace_tunnel_if_requested
        singbox_write_vless_config
        singbox_save_source vless "$SB_SOURCE" 0 60
        configure_singbox_service || return 1
        msgc "$C_GREEN" "Sing-box routing is configured via sbtun0." "Маршрутизация Sing-box настроена через sbtun0."
        return 0
    done
}

outline_b64decode() {
    data=$(printf '%s' "$1" | tr '_-' '/+')
    rem=$(( ${#data} % 4 ))
    case "$rem" in
        0) ;;
        2) data="${data}==" ;;
        3) data="${data}=" ;;
        *) return 1 ;;
    esac

    if command -v base64 >/dev/null 2>&1; then
        printf '%s' "$data" | base64 -d 2>/dev/null && return 0
        printf '%s' "$data" | base64 -D 2>/dev/null && return 0
    fi
    if command -v openssl >/dev/null 2>&1; then
        printf '%s' "$data" | openssl base64 -d -A 2>/dev/null && return 0
    fi
    return 1
}

outline_url_decode() {
    # BusyBox-friendly decoder for characters normally found in SIP002 keys.
    printf '%s' "$1" | sed \
        -e 's/%25/%/g' -e 's/%2[Ff]/\//g' \
        -e 's/%3[Aa]/:/g' -e 's/%40/@/g' -e 's/%3[Dd]/=/g' \
        -e 's/%26/\&/g' -e 's/%23/#/g' -e 's/%2[Bb]/+/g' \
        -e 's/%2[Dd]/-/g' -e 's/%5[Ff]/_/g' -e 's/%2[Ee]/./g' \
        -e 's/%20/ /g'
}

outline_parse_key() {
    OUTLINE_KEY="$1"
    case "$OUTLINE_KEY" in
        ss://*) ;;
        ssconf://*|http://*|https://*)
            msgc "$C_RED" \
                "Dynamic Outline keys are not supported in this first version. Paste a static ss:// key." \
                "Динамические ключи Outline пока не поддерживаются. Вставьте статический ключ ss://."
            return 1
        ;;
        *) return 1 ;;
    esac

    raw="${OUTLINE_KEY#ss://}"
    raw="${raw%%#*}"
    query=""
    case "$raw" in
        *\?*) query="${raw#*\?}"; raw="${raw%%\?*}" ;;
    esac
    raw="${raw%/}"

    case "&$query&" in
        *'&prefix='*|*'&plugin='*|*'&transport='*)
            msgc "$C_RED" \
                "This Outline key uses prefix/plugin/transport extensions that the OpenWrt client mode does not support yet." \
                "Этот ключ Outline использует prefix/plugin/transport, которые пока не поддерживаются режимом OpenWrt."
            return 1
        ;;
    esac

    credentials_urlencoded=0
    case "$raw" in
        *@*)
            userinfo="${raw%@*}"
            endpoint="${raw##*@}"
            case "$userinfo" in
                *:*) credentials="$userinfo"; credentials_urlencoded=1 ;;
                *) credentials=$(outline_b64decode "$userinfo") || return 1 ;;
            esac
        ;;
        *)
            decoded=$(outline_b64decode "$raw") || return 1
            case "$decoded" in *@*) ;; *) return 1 ;; esac
            credentials="${decoded%@*}"
            endpoint="${decoded##*@}"
        ;;
    esac

    case "$credentials" in *:*) ;; *) return 1 ;; esac
    OUTLINE_METHOD="${credentials%%:*}"
    OUTLINE_PASSWORD="${credentials#*:}"
    if [ "$credentials_urlencoded" = "1" ]; then
        OUTLINE_METHOD=$(outline_url_decode "$OUTLINE_METHOD")
        OUTLINE_PASSWORD=$(outline_url_decode "$OUTLINE_PASSWORD")
    fi

    endpoint=$(outline_url_decode "$endpoint")
    case "$endpoint" in
        \[*\]:*)
            OUTLINE_SERVER="${endpoint#\[}"
            OUTLINE_SERVER="${OUTLINE_SERVER%%\]*}"
            OUTLINE_PORT="${endpoint##*:}"
        ;;
        *:*)
            OUTLINE_SERVER="${endpoint%:*}"
            OUTLINE_PORT="${endpoint##*:}"
        ;;
        *) return 1 ;;
    esac

    [ -n "$OUTLINE_METHOD" ] && [ -n "$OUTLINE_PASSWORD" ] && [ -n "$OUTLINE_SERVER" ] || return 1
    case "$OUTLINE_PORT" in *[!0-9]*|'') return 1 ;; esac
    [ "$OUTLINE_PORT" -ge 1 ] 2>/dev/null && [ "$OUTLINE_PORT" -le 65535 ] 2>/dev/null || return 1
    return 0
}

outline_save_source() {
    mkdir -p /etc/routewolf
    qkey=$(singbox_shell_quote "$OUTLINE_KEY")
    cat > /etc/routewolf/outline.conf <<EOF
OUTLINE_ACCESS_KEY='$qkey'
OUTLINE_ROUTE_MODE='routewolf-safe'
OUTLINE_TUN_DEVICE='outline0'
EOF
    chmod 600 /etc/routewolf/outline.conf 2>/dev/null || true
}

outline_write_config() {
    mkdir -p /etc/sing-box
    cfg='/etc/sing-box/config.json'
    if [ -f "$cfg" ]; then
        cp "$cfg" "/etc/sing-box/config.json.routewolf-backup" 2>/dev/null || true
    fi

    method=$(json_escape "$OUTLINE_METHOD")
    password=$(json_escape "$OUTLINE_PASSWORD")
    server=$(json_escape "$OUTLINE_SERVER")

    cat > "$cfg" <<EOF
{
  "log": {
    "level": "warn"
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "outline-tun",
      "interface_name": "outline0",
      "address": ["172.20.0.1/30"],
      "mtu": 1280,
      "auto_route": false,
      "strict_route": false,
      "stack": "system"
    }
  ],
  "outbounds": [
    {
      "type": "shadowsocks",
      "tag": "outline-proxy",
      "server": "$server",
      "server_port": $OUTLINE_PORT,
      "method": "$method",
      "password": "$password"
    },
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "auto_detect_interface": true,
    "final": "outline-proxy"
  }
}
EOF
    chmod 600 "$cfg" 2>/dev/null || true
}

configure_outline_service() {
    mkdir -p /etc/config /etc/sing-box

    if ! uci -q get sing-box.main >/dev/null 2>&1; then
        uci set sing-box.main='sing-box'
    fi
    uci set sing-box.main.enabled='1'
    uci set sing-box.main.user='root'
    uci set sing-box.main.conffile='/etc/sing-box/config.json'
    uci set sing-box.main.workdir='/usr/share/sing-box'
    uci commit sing-box 2>/dev/null || true

    sing-box check -c /etc/sing-box/config.json >/tmp/routewolf-outline-check.log 2>&1 || {
        msgc "$C_RED" \
            "Outline configuration check failed. See /tmp/routewolf-outline-check.log" \
            "Проверка конфигурации Outline не прошла. Смотрите /tmp/routewolf-outline-check.log"
        tail -n 20 /tmp/routewolf-outline-check.log 2>/dev/null || true
        return 1
    }

    /etc/init.d/sing-box enable >/dev/null 2>&1 || true
    /etc/init.d/sing-box restart >/dev/null 2>&1 || /etc/init.d/sing-box start >/dev/null 2>&1 || {
        msgc "$C_RED" "Outline client service failed to start." "Клиент Outline не запустился."
        return 1
    }

    i=0
    while [ "$i" -lt 25 ]; do
        ip link show outline0 >/dev/null 2>&1 && break
        sleep 1
        i=$((i+1))
    done
    if ! ip link show outline0 >/dev/null 2>&1; then
        msgc "$C_RED" \
            "outline0 was not created. The ordinary WAN internet was left unchanged." \
            "Интерфейс outline0 не создан. Обычный интернет через WAN оставлен без изменений."
        return 1
    fi

    OUTLINE_ROUTE_DEV='outline0'
    TUNNEL='outline'
    route_vpn
    return 0
}

configure_outline_menu() {
    ui_header "$(prompt "Outline setup" "Настройка Outline")"
    msgc "$C_YELLOW" \
        "Initial test mode: static ss:// keys only. RouteWolf uses the OpenWrt sing-box package as a Shadowsocks client engine." \
        "Начальный тестовый режим: только статические ключи ss://. RouteWolf использует пакет sing-box из OpenWrt как клиент Shadowsocks."
    msgc "$C_GREEN" \
        "Safe routing: auto_route is disabled; only domains/IPs selected by RouteWolf use Outline." \
        "Безопасная маршрутизация: auto_route отключён; через Outline идут только выбранные RouteWolf домены/IP."

    while true; do
        printf "%s" "$(prompt "Paste Outline ss:// access key (or c to cancel): " "Вставьте ключ Outline ss:// (или c для отмены): ")"
        read -r OUTLINE_KEY
        case "$OUTLINE_KEY" in c|C|cancel|отмена) return 1 ;; esac
        if ! outline_parse_key "$OUTLINE_KEY"; then
            msgc "$C_RED" \
                "Could not parse this Outline key. Use an ordinary static ss:// key from Outline Manager." \
                "Не удалось разобрать ключ Outline. Используйте обычный статический ключ ss:// из Outline Manager."
            continue
        fi

        install_singbox_packages || return 1
        outline_write_config
        outline_save_source
        configure_outline_service || return 1
        msgc "$C_GREEN" "Outline routing is configured through outline0." "Маршрутизация Outline настроена через outline0."
        return 0
    done
}

cfg_get_section_value() {
    section="$1"; key="$2"; file="$3"
    awk -v section="$section" -v key="$key" '
        /^[[:space:]]*\[/ { in_section=(index($0, "[" section "]") > 0); next }
        in_section {
            line=$0
            sub(/[[:space:]]*[#;].*/, "", line)
            split(line, a, "=")
            k=a[1]; v=substr(line, index(line, "=")+1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            if (tolower(k)==tolower(key)) { print v; exit }
        }' "$file"
}

cfg_get_endpoint_host() { echo "$1" | sed 's#^\[##; s#\]##; s#:[0-9][0-9]*$##'; }
cfg_get_endpoint_port() { echo "$1" | sed -n 's#.*:\([0-9][0-9]*\)$#\1#p'; }

routewolf_valid_mtu() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 576 ] 2>/dev/null && [ "$1" -le 9000 ] 2>/dev/null
}

routewolf_mtu_or_default() {
    _mtu="$1"
    _default="$2"
    routewolf_valid_mtu "$_default" || _default="1280"
    routewolf_valid_mtu "$_mtu" && echo "$_mtu" || echo "$_default"
}

routewolf_apply_interface_mtu() {
    _iface="$1"
    _mtu="$2"
    _default="$3"
    _mtu="$(routewolf_mtu_or_default "$_mtu" "$_default")"
    [ -n "$_iface" ] || return 0
    uci set "network.$_iface.mtu=$_mtu" >/dev/null 2>&1 || return 0
    if ip link show "$_iface" >/dev/null 2>&1; then
        ip link set dev "$_iface" mtu "$_mtu" >/dev/null 2>&1 || true
    fi
    msgc "$C_GREEN" "MTU for $_iface set to $_mtu" "MTU для $_iface установлен $_mtu"
}


# Configuration compatibility and installed package capability are different:
# a 3.1 package may serve an older profile without rewriting its parameters.
routewolf_rd05_build() {
    [ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = xiaomi,r4-rd05 ] &&
        grep -Fxq "DISTRIB_REVISION='r0-890a150'" /etc/openwrt_release &&
        grep -Fxq "DISTRIB_TARGET='realtek/rtl8197f'" /etc/openwrt_release &&
        grep -Fxq "DISTRIB_ARCH='mipsel_24kc'" /etc/openwrt_release &&
        [ "$(opkg status kernel | sed -n 's/^Version: //p')" = '6.6.114~655b45e08d2b8e0a6ef18fdd2c9c495a-r1' ]
}

routewolf_rd05_install() (
    routewolf_rd05_build || exit 1
    local assets work branch file
    assets="$SCRIPT_DIR/platforms/rd05-r0-890a150"
    branch=${ROUTEWOLF_BRANCH:-main}
    case "$branch" in main|testing) ;; *) exit 1 ;; esac
    work=$(mktemp -d /tmp/routewolf-rd05.XXXXXX) || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    while read -r digest file; do
        case "$file" in ''|*[!A-Za-z0-9._~-]*) exit 1 ;; esac
        if [ -f "$assets/$file" ]; then
            cp "$assets/$file" "$work/$file" || exit 1
        else
            (ulimit -f 4096; download_url_to_file \
                "https://raw.githubusercontent.com/dagmagnat/RouteWolf/$branch/packages/rd05-r0-890a150/$file" \
                "$work/$file") || exit 1
        fi
    done < "$assets/$1.sha256"
    (cd "$work" && sha256sum -c "$assets/$1.sha256") || exit 1
    sh "$assets/install-deps.sh" "$1" "$work"
)

routewolf_rd03v2_standard() {
    local helper="$SCRIPT_DIR/platforms/rd03v2-v1.14-standard/install-deps.sh"
    [ -r "$helper" ] || return 1
    if [ "${1:-probe}" = probe ]; then
        sh "$helper" probe 2>/dev/null
    else
        sh "$helper" "$1"
    fi
}

routewolf_rd03v2_repo() {
    local release=/etc/openwrt_release
    local repo=https://adcds.github.io/openwrt-xiaomi-ax3000t-rd03v2/v2/v2.1.4/packages.adb
    [ -r /etc/rd03v2-release ] || return 1
    [ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = xiaomi,mi-router-ax3000t-v2 ] || return 1
    [ "$(uname -r)" = 6.18.55 ] || return 1
    grep -Fxq "RD03V2_TAG='v2.1.4'" /etc/rd03v2-release &&
        grep -Fxq "RD03V2_REPO='$repo'" /etc/rd03v2-release &&
        grep -Fxq "DISTRIB_REVISION='r0+38072-a673900609'" "$release" &&
        grep -Fxq "DISTRIB_TARGET='qualcommax/ipq50xx'" "$release" &&
        grep -Fxq "DISTRIB_ARCH='aarch64_cortex-a53'" "$release" &&
        grep -Fxq "$repo" /etc/apk/repositories.d/distfeeds.list || return 1
    printf '%s\n' "$repo"
}

routewolf_xwrt_build() {
    local release distribution target arch board kernel
    release=$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'$/\1/p" /etc/openwrt_release)
    [ -z "${1:-}" ] || [ "$1" = "$release" ] || return 1
    [ "$release" = 26.10_b202611201234 ] || return 1
    distribution=$(sed -n "s/^DISTRIB_ID='\([^']*\)'$/\1/p" /etc/openwrt_release)
    target=$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'$/\1/p" /etc/openwrt_release)
    arch=$(sed -n "s/^DISTRIB_ARCH='\([^']*\)'$/\1/p" /etc/openwrt_release)
    board=$(cat /tmp/sysinfo/board_name 2>/dev/null)
    [ "$distribution:$target:$arch:$board" = X-WRT:ramips/mt7620:mipsel_24kc:xiaomi,miwifi-r3 ] || return 1
    [ "$(uname -r)" = 6.18.64 ] || return 1
    kernel=$(opkg status kernel 2>/dev/null | sed -n 's/^Version: //p')
    [ -z "$kernel" ] || [ "$kernel" = '6.18.64~3184648b45779bbd00eb79855ba7b3a3-r1' ]
}

routewolf_xwrt_fingerprints() {
    cat <<'XWRT_FILES'
97bd2fd7e09d8e292ae9a58411e0e1f1ca65a804255edd18c521665f457bb392  lib/modules/6.18.64/ip6_udp_tunnel.ko
b10c659b01bf21421eec3697373998887cfdad0e0206d42fc8a40992dce2c1e3  lib/modules/6.18.64/libchacha.ko
d911be6048ff28e02a86678a92e9e0a286fb6c9be7110723c4fd4fdd11405b1b  lib/modules/6.18.64/libchacha20poly1305.ko
80e0fc10656e0b82711dad285c4de5a59453101823d3186026884d9224199ffd  lib/modules/6.18.64/libcurve25519.ko
7b4a43232669857667c21fa80b9fc0daf3c107bbad44bd2c54a43c8c9e088f28  lib/modules/6.18.64/libpoly1305.ko
625720d484b576f9584f81ed6c1702114e56ae32784fcd8cf59b613247b04e2c  lib/modules/6.18.64/udp_tunnel.ko
9867908162fdb2166e36d0683232b76bbea5b890d9b328b2f1f69a3ff46409b4  lib/modules/6.18.64/wireguard.ko
cf668c1149f6294b27fb80b6b7d0531a980e61ef765c5711cba208933b17a729  lib/libc.so
XWRT_FILES
}

routewolf_xwrt_verify() (
    routewolf_xwrt_build || exit 1
    cd / || exit 1
    routewolf_xwrt_fingerprints | sha256sum -c - >/dev/null 2>&1
)

routewolf_xwrt_assets() {
    cat <<'XWRT_ASSETS'
b0a2ada62dac47c58d96ffe81dda67df1d2c0d69192f4f2928379c23fbc8715d  build.env
f1514887a2af53cf9a4e402303590aaf0ae8f0156b58fca82c90310a4be3fdd9  SHA256SUMS
5aeece5c085771ecc966235acced13e887257a0ec4e49218bec1c7512c02e9c4  firmware-modules.sha256
f30a518e292bef54c5fa94d31fa119cc2273f0b725535ea89f483365e52cf032  firmware-inventory
8cbef4630ed9548b5ec1ba0051557e66bea4505b084ef0731d847ad7193835a4  install-local.sh
885d3eec7368fbbcaa6bb0f5d37abbbac62291f0ee74d5bbed0f0bca8d774986  amneziawg-tools_3.1.20260812-r1_mipsel_24kc.ipk
73eb52906887dd8f987cc4a5ca5ae2e215a9bbcfee5749171c69a54f901e5ca7  kmod-amneziawg_6.18.64.3.1.20261113.02-r1_mipsel_24kc.ipk
XWRT_ASSETS
}

routewolf_xwrt_install_awg() (
    routewolf_xwrt_build && routewolf_xwrt_verify || {
        msgc "$C_RED" 'X-Wrt model, exact build, kernel or original files do not match the tested AWG package.' \
            'Модель, точная сборка X-Wrt, ядро или штатные файлы не совпадают с проверенным пакетом AWG.'
        exit 1
    }
    local work branch path url digest file
    branch=${ROUTEWOLF_BRANCH:-$(cat /etc/routewolf/channel 2>/dev/null || echo main)}
    case "$branch" in ''|/*|*..*|*[!A-Za-z0-9._/-]*) exit 1 ;; esac
    path=packages/x-wrt/26.10_b202611201234/ramips-mt7620/r1
    url="https://raw.githubusercontent.com/dagmagnat/RouteWolf/$branch/$path"
    work=$(mktemp -d /tmp/routewolf-xwrt-awg.XXXXXX) || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    routewolf_xwrt_assets > "$work/assets.sha256"
    while read -r digest file; do
        if [ -f "$SCRIPT_DIR/$path/$file" ]; then
            cp "$SCRIPT_DIR/$path/$file" "$work/$file" || exit 1
        else
            # Bound a response before checksum validation on routers with small RAM.
            (ulimit -f 128; download_url_to_file "$url/$file" "$work/$file") || exit 1
        fi
    done < "$work/assets.sha256"
    (cd "$work" && sha256sum -c assets.sha256) || exit 1
    sh "$work/install-local.sh" --install || exit 1
    mkdir -p /etc/routewolf
    printf '%s\n' 'xwrt-r3 26.10_b202611201234 ramips/mt7620 r1' > /etc/routewolf/awg-package-source
)

routewolf_xwrt_base_ready() {
    local tool
    routewolf_xwrt_verify || return 1
    for tool in nft ip uci ubus jsonfilter dnsmasq fw4 uclient-fetch; do
        command -v "$tool" >/dev/null 2>&1 || return 1
    done
    dnsmasq --version 2>/dev/null | grep -q ' nftset' || return 1
    [ -d /usr/share/luci/menu.d ] && [ -x /etc/init.d/rpcd ]
}

routewolf_xwrt_prepare_ca() (
    [ ! -s /etc/ssl/certs/ca-certificates.crt ] || exit 0
    routewolf_xwrt_base_ready || exit 1
    local work assets
    assets="$SCRIPT_DIR/platforms/xwrt-r3-26.10"
    (cd "$assets" && sha256sum -c SHA256SUMS) || exit 1
    # CLEAN_IPKG removed the libc record, but its original bytes were checked above.
    if ! opkg status libc | grep -q '^Status: .* installed$'; then
        mkdir -p /etc/routewolf /usr/lib/opkg/info
        [ -e /etc/routewolf/xwrt-opkg-status.before-ca ] ||
            cp /usr/lib/opkg/status /etc/routewolf/xwrt-opkg-status.before-ca
        printf '\nPackage: libc\nVersion: 1.2.6-r5\nStatus: install ok installed\nEssential: yes\nArchitecture: mipsel_24kc\n\n' >> /usr/lib/opkg/status
        [ -e /usr/lib/opkg/info/libc.list ] || printf '/lib/libc.so\n' > /usr/lib/opkg/info/libc.list
    fi
    work=$(mktemp -d /tmp/routewolf-xwrt-ca.XXXXXX) || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    mkdir "$work/lists"
    printf 'dest root /\ndest ram /tmp\nlists_dir ext %s/lists\noption overlay_root /overlay\narch all 1\narch noarch 1\narch mipsel_24kc 10\n' "$work" > "$work/opkg.conf"
    opkg -f "$work/opkg.conf" install "$assets/ca-bundle_20241223-1_all.ipk" "$assets/ca-certificates_20241223-1_all.ipk"
)

awg_generation_rank() {
    case "$1" in 1.0) echo 10 ;; 1.5) echo 15 ;; 2.0) echo 20 ;; 3.1) echo 31 ;; *) echo 0 ;; esac
}

awg_ensure_legacy_command() {
    # Older official AWG IPKs install /usr/bin/amneziawg, not awg. Only
    # expose that package-owned binary when its netifd helper selects it.
    command -v awg >/dev/null 2>&1 && return 0
    [ ! -e /usr/bin/awg ] && [ ! -L /usr/bin/awg ] || return 1
    [ -x /usr/bin/amneziawg ] || return 1
    pkg_is_installed amneziawg-tools || return 1
    opkg files amneziawg-tools 2>/dev/null | grep -Fxq /usr/bin/amneziawg || return 1
    grep -Fxq 'WG=/usr/bin/amneziawg' /lib/netifd/proto/amneziawg.sh || return 1
    mkdir -p /etc/routewolf || return 1
    ln -s /usr/bin/amneziawg /usr/bin/awg || return 1
    if ! printf '%s\n' /usr/bin/amneziawg > /etc/routewolf/legacy-awg-command; then
        rm -f /usr/bin/awg
        return 1
    fi
}

awg_generation_supports() {
    [ "$(awg_generation_rank "$1")" -ge "$(awg_generation_rank "$2")" ] &&
    [ "$(awg_generation_rank "$1")" -gt 0 ]
}

# Catalog hints are separate from the installed module capability. OPKG/APK
# still validates the exact target and kernel ABI before installing a build.
awg_release_generation() {
    case "$1" in
        SNAPSHOT)
            routewolf_rd05_build || routewolf_rd03v2_standard || routewolf_rd03v2_repo >/dev/null || return 1
            echo 3.1
            ;;
        26.10_b202611201234) routewolf_xwrt_build "$1" || return 1; echo 3.1 ;;
        23.05.5) echo 1.0 ;;
        23.05.6|24.10.[3-7]|25.12.[0-3]) echo 2.0 ;;
        24.10.8|25.12.4|25.12.5) echo 3.1 ;;
        *) return 1 ;;
    esac
}

awg_supported_profiles() {
    case "$1" in
        1.0) echo '1.0' ;;
        1.5) echo '1.0, 1.5' ;;
        2.0) echo '1.0, 1.5, 2.0' ;;
        3.1) echo '1.0, 1.5, 2.0, 3.1' ;;
        *) return 1 ;;
    esac
}

awg_can_install_profile() {
    local catalog
    awg_generation_supports "$2" "$1" && return 0
    catalog=$(awg_release_generation "$3") || return 0
    awg_generation_supports "$catalog" "$1"
}

print_awg_compatibility() {
    local release installed available versions
    release=$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'$/\1/p" /etc/openwrt_release)
    installed=$(awg_installed_generation 2>/dev/null || :)
    available=$(awg_release_generation "$release" || :)
    if [ -n "$installed" ]; then
        versions=$(awg_supported_profiles "$installed")
        msg "Installed AmneziaWG $installed. Supported profiles $versions." \
            "Установлен AmneziaWG $installed. Поддерживаемые конфиги $versions."
    fi
    if [ -n "$available" ] && ! awg_generation_supports "$installed" "$available"; then
        versions=$(awg_supported_profiles "$available")
        msg "OpenWrt $release has AWG $available in the build catalog, profiles $versions. Package/kernel compatibility is checked at installation." \
            "В каталоге сборок для OpenWrt $release есть AWG $available, конфиги $versions. Совместимость пакетов с ядром проверяется при установке."
    fi
    if [ -z "$installed$available" ]; then
        msg "AmneziaWG version support requires checking packages for this build." \
            "Поддержка версий AmneziaWG требует проверки пакетов для этой сборки."
    fi
}

awg_installed_generation() {
    # The 2.0 tools historically also used a 1.0.* version string. Check the
    # installed netifd helper's supported options rather than that prefix alone.
    for _awg_proto in /lib/netifd/proto/amneziawg.sh /lib/netifd/proto/awg.sh; do
        [ -f "$_awg_proto" ] || continue
        if grep -q 'awg_random_trailers' "$_awg_proto"; then
            awg --version 2>/dev/null | grep -q '3\.1\.' || return 1
            if [ -r /sys/module/amneziawg/version ] &&
               ! grep -q '^3\.1\.' /sys/module/amneziawg/version; then
                msgc "$C_RED" "An older AWG kernel module is still loaded. Reboot the router after the package upgrade, then run setup again." \
                    "В ядре ещё загружен старый модуль AWG. После обновления пакетов перезагрузите роутер и повторите настройку." >&2
                return 1
            fi
            echo 3.1
        elif grep -q 'awg_s3' "$_awg_proto"; then echo 2.0
        elif grep -q 'awg_i1' "$_awg_proto"; then echo 1.5
        else echo 1.0
        fi
        return 0
    done
    return 1
}

awg_choose_profile_mode() {
    AWG_S3=""
    AWG_S4=""
    AWG_I1=""
    AWG_I2=""
    AWG_I3=""
    AWG_I4=""
    AWG_I5=""
    AWG_HEADER_PROTECTION_KEY=""
    AWG_CONTENT_PADDING_ADDITION=""
    AWG_REKEY_AFTER_TIME=""
    AWG_REKEY_TIMEOUT=""
    AWG_REJECT_AFTER_TIME=""
    AWG_KEEPALIVE_TIMEOUT=""
    AWG_MAX_HANDSHAKE_ATTEMPTS=""
    AWG_RANDOM_TRAILERS=""
    AWG_DISABLE_COOKIES=""
    AWG_PROFILE_MODE="${ROUTEWOLF_AWG_MODE:-}"
    while true; do
        if [ -z "$AWG_PROFILE_MODE" ]; then
            ui_header "$(prompt "AmneziaWG profile version" "Версия конфига AmneziaWG")"
            echo "1) $(prompt "Automatic: detect after entering the config [default]" "Автоматически: определить после ввода конфига [по умолчанию]")"
            echo "2) AmneziaWG 1.5"
            echo "3) AmneziaWG 2.0"
            echo "4) AmneziaWG 3.1"
            echo "5) AmneziaWG 1.0 (legacy)"
            ask_same_line "Choice [1]: " "Выбор [1]: " AWG_PROFILE_MODE
            AWG_PROFILE_MODE=${AWG_PROFILE_MODE:-1}
        fi
        case "$AWG_PROFILE_MODE" in
            1|auto) AWG_PROFILE_MODE=auto; return 0 ;;
            2|1.5) AWG_PROFILE_MODE=1.5; return 0 ;;
            3|2.0) AWG_PROFILE_MODE=2.0; return 0 ;;
            4|3.1) AWG_PROFILE_MODE=3.1; return 0 ;;
            5|1.0) AWG_PROFILE_MODE=1.0; return 0 ;;
            *) msgc "$C_RED" "Choose auto, 1.0, 1.5, 2.0 or 3.1." "Выберите auto, 1.0, 1.5, 2.0 или 3.1."; AWG_PROFILE_MODE="" ;;
        esac
    done
}

awg_boolean_value() {
    case "$1" in
        '') printf '\n' ;;
        1|on|On|ON|true|True|TRUE|yes|Yes|YES) echo 1 ;;
        0|off|Off|OFF|false|False|FALSE|no|No|NO) echo 0 ;;
        *) return 1 ;;
    esac
}

awg_detect_profile_generation() {
    AWG_PROFILE_AMBIGUOUS=0
    if [ -n "$AWG_HEADER_PROTECTION_KEY$AWG_CONTENT_PADDING_ADDITION$AWG_REKEY_AFTER_TIME$AWG_REKEY_TIMEOUT$AWG_REJECT_AFTER_TIME$AWG_KEEPALIVE_TIMEOUT$AWG_MAX_HANDSHAKE_ATTEMPTS$AWG_RANDOM_TRAILERS$AWG_DISABLE_COOKIES" ]; then
        AWG_CONFIG_MIN_VERSION=3.1
    elif { [ -n "$AWG_S3" ] && [ "$AWG_S3" != 0 ]; } ||
         { [ -n "$AWG_S4" ] && [ "$AWG_S4" != 0 ]; } ||
         printf '%s\n' "$AWG_H1" "$AWG_H2" "$AWG_H3" "$AWG_H4" | grep -Eq '^[0-9]+-[0-9]+$'; then
        AWG_CONFIG_MIN_VERSION=2.0
    elif [ -n "$AWG_I1$AWG_I2$AWG_I3$AWG_I4$AWG_I5" ]; then
        AWG_CONFIG_MIN_VERSION=1.5
    else
        AWG_CONFIG_MIN_VERSION=1.0
        AWG_PROFILE_AMBIGUOUS=1
    fi
}

awg_resolve_profile_version() {
    AWG_RANDOM_TRAILERS="$(awg_boolean_value "$AWG_RANDOM_TRAILERS")" || {
        msgc "$C_RED" "Invalid RandomTrailers: use on/off or 1/0." "Некорректный RandomTrailers: используйте on/off или 1/0."; return 1;
    }
    AWG_DISABLE_COOKIES="$(awg_boolean_value "$AWG_DISABLE_COOKIES")" || {
        msgc "$C_RED" "Invalid DisableCookies: use on/off or 1/0." "Некорректный DisableCookies: используйте on/off или 1/0."; return 1;
    }
    awg_detect_profile_generation
    if [ "$AWG_PROFILE_MODE" = auto ]; then
        AWG_PROFILE_VERSION="$AWG_CONFIG_MIN_VERSION"
        if [ "$AWG_PROFILE_AMBIGUOUS" = 1 ]; then
            msg "Only basic AWG parameters are present; minimum required compatibility is 1.0. No newer-only fields were found." \
                "В конфиге только базовые параметры: достаточно совместимости 1.0. Параметры новых версий не обнаружены."
        fi
    else
        AWG_PROFILE_VERSION="$AWG_PROFILE_MODE"
        if ! awg_generation_supports "$AWG_PROFILE_VERSION" "$AWG_CONFIG_MIN_VERSION"; then
            msgc "$C_RED" "Config parameters require AWG $AWG_CONFIG_MIN_VERSION; selected $AWG_PROFILE_VERSION. No parameters were discarded." \
                "Параметры конфига требуют AWG $AWG_CONFIG_MIN_VERSION; выбрана $AWG_PROFILE_VERSION. Параметры не были отброшены."
            return 1
        fi
    fi
    msg "AmneziaWG profile compatibility: $AWG_PROFILE_VERSION" "Совместимость конфига AmneziaWG: $AWG_PROFILE_VERSION"
    return 0
}

awg_set_optional_uci() {
    if [ -n "$3" ]; then
        uci set "network.$1.awg_$2=$3"
    else
        uci -q delete "network.$1.awg_$2" 2>/dev/null || true
    fi
}

awg_apply_optional_config() {
    awg_set_optional_uci "$1" s3 "$AWG_S3" || return 1
    awg_set_optional_uci "$1" s4 "$AWG_S4" || return 1
    awg_set_optional_uci "$1" i1 "$AWG_I1" || return 1
    awg_set_optional_uci "$1" i2 "$AWG_I2" || return 1
    awg_set_optional_uci "$1" i3 "$AWG_I3" || return 1
    awg_set_optional_uci "$1" i4 "$AWG_I4" || return 1
    awg_set_optional_uci "$1" i5 "$AWG_I5" || return 1
    awg_set_optional_uci "$1" header_protection_key "$AWG_HEADER_PROTECTION_KEY" || return 1
    awg_set_optional_uci "$1" content_padding_addition "$AWG_CONTENT_PADDING_ADDITION" || return 1
    awg_set_optional_uci "$1" rekey_after_time "$AWG_REKEY_AFTER_TIME" || return 1
    awg_set_optional_uci "$1" rekey_timeout "$AWG_REKEY_TIMEOUT" || return 1
    awg_set_optional_uci "$1" reject_after_time "$AWG_REJECT_AFTER_TIME" || return 1
    awg_set_optional_uci "$1" keepalive_timeout "$AWG_KEEPALIVE_TIMEOUT" || return 1
    awg_set_optional_uci "$1" max_handshake_attempts "$AWG_MAX_HANDSHAKE_ATTEMPTS" || return 1
    awg_set_optional_uci "$1" random_trailers "$AWG_RANDOM_TRAILERS" || return 1
    awg_set_optional_uci "$1" disable_cookies "$AWG_DISABLE_COOKIES" || return 1
    return 0
}

awg_ask_optional_config() {
    if [ "$AWG_PROFILE_MODE" != 1.0 ]; then
        if [ "$AWG_PROFILE_MODE" != 1.5 ]; then
            ask_line "Enter S3 [optional]:" "Введите S3 [необязательно]:" AWG_S3
            ask_line "Enter S4 [optional]:" "Введите S4 [необязательно]:" AWG_S4
        fi
        ask_line "Enter I1 [optional]:" "Введите I1 [необязательно]:" AWG_I1
        ask_line "Enter I2 [optional]:" "Введите I2 [необязательно]:" AWG_I2
        ask_line "Enter I3 [optional]:" "Введите I3 [необязательно]:" AWG_I3
        ask_line "Enter I4 [optional]:" "Введите I4 [необязательно]:" AWG_I4
        ask_line "Enter I5 [optional]:" "Введите I5 [необязательно]:" AWG_I5
    fi
    case "$AWG_PROFILE_MODE" in auto|3.1)
        ask_line "Enter HeaderProtectionKey [optional]:" "Введите HeaderProtectionKey [необязательно]:" AWG_HEADER_PROTECTION_KEY
        ask_line "Enter ContentPaddingAddition [optional]:" "Введите ContentPaddingAddition [необязательно]:" AWG_CONTENT_PADDING_ADDITION
        ask_line "Enter RekeyAfterTime [optional]:" "Введите RekeyAfterTime [необязательно]:" AWG_REKEY_AFTER_TIME
        ask_line "Enter RekeyTimeout [optional]:" "Введите RekeyTimeout [необязательно]:" AWG_REKEY_TIMEOUT
        ask_line "Enter RejectAfterTime [optional]:" "Введите RejectAfterTime [необязательно]:" AWG_REJECT_AFTER_TIME
        ask_line "Enter KeepaliveTimeout [optional]:" "Введите KeepaliveTimeout [необязательно]:" AWG_KEEPALIVE_TIMEOUT
        ask_line "Enter MaxHandshakeAttempts [optional]:" "Введите MaxHandshakeAttempts [необязательно]:" AWG_MAX_HANDSHAKE_ATTEMPTS
        ask_line "Enter RandomTrailers [on/off, optional]:" "Введите RandomTrailers [on/off, необязательно]:" AWG_RANDOM_TRAILERS
        ask_line "Enter DisableCookies [on/off, optional]:" "Введите DisableCookies [on/off, необязательно]:" AWG_DISABLE_COOKIES
    ;; esac
}

parse_awg_config_file() {
    cfg="$1"
    AWG_PRIVATE_KEY=$(cfg_get_section_value Interface PrivateKey "$cfg")
    AWG_IP=$(cfg_get_section_value Interface Address "$cfg")
    AWG_DNS=$(cfg_get_section_value Interface DNS "$cfg")
    AWG_MTU=$(cfg_get_section_value Interface MTU "$cfg")
    AWG_JC=$(cfg_get_section_value Interface Jc "$cfg")
    AWG_JMIN=$(cfg_get_section_value Interface Jmin "$cfg")
    AWG_JMAX=$(cfg_get_section_value Interface Jmax "$cfg")
    AWG_S1=$(cfg_get_section_value Interface S1 "$cfg")
    AWG_S2=$(cfg_get_section_value Interface S2 "$cfg")
    AWG_H1=$(cfg_get_section_value Interface H1 "$cfg")
    AWG_H2=$(cfg_get_section_value Interface H2 "$cfg")
    AWG_H3=$(cfg_get_section_value Interface H3 "$cfg")
    AWG_H4=$(cfg_get_section_value Interface H4 "$cfg")
    AWG_S3=$(cfg_get_section_value Interface S3 "$cfg")
    AWG_S4=$(cfg_get_section_value Interface S4 "$cfg")
    AWG_I1=$(cfg_get_section_value Interface I1 "$cfg")
    AWG_I2=$(cfg_get_section_value Interface I2 "$cfg")
    AWG_I3=$(cfg_get_section_value Interface I3 "$cfg")
    AWG_I4=$(cfg_get_section_value Interface I4 "$cfg")
    AWG_I5=$(cfg_get_section_value Interface I5 "$cfg")
    AWG_HEADER_PROTECTION_KEY=$(cfg_get_section_value Interface HeaderProtectionKey "$cfg")
    AWG_CONTENT_PADDING_ADDITION=$(cfg_get_section_value Interface ContentPaddingAddition "$cfg")
    AWG_REKEY_AFTER_TIME=$(cfg_get_section_value Interface RekeyAfterTime "$cfg")
    AWG_REKEY_TIMEOUT=$(cfg_get_section_value Interface RekeyTimeout "$cfg")
    AWG_REJECT_AFTER_TIME=$(cfg_get_section_value Interface RejectAfterTime "$cfg")
    AWG_KEEPALIVE_TIMEOUT=$(cfg_get_section_value Interface KeepaliveTimeout "$cfg")
    AWG_MAX_HANDSHAKE_ATTEMPTS=$(cfg_get_section_value Interface MaxHandshakeAttempts "$cfg")
    AWG_RANDOM_TRAILERS=$(cfg_get_section_value Interface RandomTrailers "$cfg")
    AWG_DISABLE_COOKIES=$(cfg_get_section_value Interface DisableCookies "$cfg")
    AWG_PUBLIC_KEY=$(cfg_get_section_value Peer PublicKey "$cfg")
    AWG_PRESHARED_KEY=$(cfg_get_section_value Peer PresharedKey "$cfg")
    AWG_ALLOWED_IPS=$(cfg_get_section_value Peer AllowedIPs "$cfg")
    AWG_KEEPALIVE=$(cfg_get_section_value Peer PersistentKeepalive "$cfg")
    endpoint_full=$(cfg_get_section_value Peer Endpoint "$cfg")
    AWG_ENDPOINT=$(cfg_get_endpoint_host "$endpoint_full")
    AWG_ENDPOINT_PORT=$(cfg_get_endpoint_port "$endpoint_full")
    AWG_ENDPOINT_PORT=${AWG_ENDPOINT_PORT:-51820}
    for _awg_beta_key in Itime J1 J2 J3; do
        if [ -n "$(cfg_get_section_value Interface "$_awg_beta_key" "$cfg")" ]; then
            msgc "$C_RED" "Legacy beta option $_awg_beta_key is unsupported by current OpenWrt AWG packages." \
                "Параметр старой беты $_awg_beta_key не поддерживается текущими пакетами AWG для OpenWrt."
            return 1
        fi
    done
    return 0
}


ask_yes_no_global() {
    prompt="$1"
    default_answer="$2"
    while true; do
        read -r -p "$prompt (y/n) [$default_answer]: " answer
        answer=${answer:-$default_answer}
        is_back "$answer" && return 2
        case "$answer" in
            y|Y|yes|YES|Yes|д|Д|да|ДА|Да) return 0 ;;
            n|N|no|NO|No|н|Н|нет|НЕТ|Нет) return 1 ;;
            *) echo "Please enter y or n / Введите y или n" ;;
        esac
    done
}

uci_sections_by_option() {
    uci -X show "$1" 2>/dev/null | awk -F= -v type="$2" -v field=".$3" -v value="'$4'" '
        $2 == type { sections[$1] = 1 }
        $2 == value && substr($1, length($1) - length(field) + 1) == field {
            section = substr($1, 1, length($1) - length(field))
            if (section in sections) print section
        }'
}

delete_uci_sections_by_name() {
    local section
    for section in $(uci_sections_by_option "$1" "$2" name "$3"); do
        uci -q delete "$section" || return 1
    done
}

delete_uci_sections_by_type() {
    config="$1"
    type="$2"
    while uci -q delete "${config}.@${type}[0]" 2>/dev/null; do :; done
}

detect_existing_routing_config() {
    EXISTING_TUNNEL=""
    EXISTING_IFACE=""

    if [ -f /etc/routewolf-subscription/mode ]; then
        EXISTING_TUNNEL="singbox-subscription"
        EXISTING_IFACE="rwsub0"
    elif [ "$(uci -q get network.awg0.proto 2>/dev/null)" = "amneziawg" ]; then
        EXISTING_TUNNEL="awg"
        EXISTING_IFACE="awg0"
    elif [ "$(uci -q get network.wg0.proto 2>/dev/null)" = "wireguard" ]; then
        EXISTING_TUNNEL="wg"
        EXISTING_IFACE="wg0"
    elif [ -n "$(uci -q get openvpn.routewolf.config 2>/dev/null)" ] || [ -n "$(uci -q get openvpn.routing_openwrt.config 2>/dev/null)" ]; then
        EXISTING_TUNNEL="ovpn"
        EXISTING_IFACE="${OVPN_ROUTE_DEV:-tun0}"
    elif uci show network 2>/dev/null | grep -q '^network\.@amneziawg_awg0\['; then
        # Orphaned peer section without network.awg0 interface: previous broken cleanup/install.
        EXISTING_TUNNEL="0"
        EXISTING_IFACE="orphaned-awg0-peer"
    elif uci show network 2>/dev/null | grep -q '^network\.@wireguard_wg0\['; then
        EXISTING_TUNNEL="0"
        EXISTING_IFACE="orphaned-wg0-peer"
    elif [ -f /etc/routewolf/route.conf ]; then
        old_route_dev=$(grep -m1 "^VPN_ROUTE_DEV=" /etc/routewolf/route.conf 2>/dev/null | cut -d= -f2 | tr -d "'")
        old_route_dev=$(echo "$old_route_dev" | tr -d '"')
        case "$old_route_dev" in
            awg0) EXISTING_TUNNEL="awg"; EXISTING_IFACE="awg0" ;;
            wg0) EXISTING_TUNNEL="wg"; EXISTING_IFACE="wg0" ;;
            sbtun0) EXISTING_TUNNEL="singbox"; EXISTING_IFACE="sbtun0" ;;
            outline0) EXISTING_TUNNEL="outline"; EXISTING_IFACE="outline0" ;;
            tun*) EXISTING_TUNNEL="ovpn"; EXISTING_IFACE="$old_route_dev" ;;
        esac
    fi

    if [ -n "$EXISTING_TUNNEL" ]; then
        return 0
    fi

    if [ "$(uci -q get network.vpn_route.table 2>/dev/null)" = "vpn" ] ||        uci show network 2>/dev/null | grep -q "mark0x1" ||        uci show firewall 2>/dev/null | grep -q "name='mark_domains'" ||        [ -f /etc/routewolf/user.conf ]; then
        EXISTING_TUNNEL="0"
        EXISTING_IFACE="unknown"
        return 0
    fi

    return 1
}

cleanup_existing_routing_config() {
    msgc "$C_YELLOW" "Removing old project tunnel/routing config..." "Удаляю старый конфиг туннеля/маршрутизации проекта..."

    if [ -x /etc/routewolf-subscription/manage ]; then
        /etc/routewolf-subscription/manage remove || return 1
    fi

    # Stop the old monitor first so it cannot restart a tunnel while it is being replaced.
    /etc/init.d/routewolf-watchdog stop >/dev/null 2>&1 || true
    /etc/init.d/routewolf-watchdog disable >/dev/null 2>&1 || true
    /etc/init.d/routewolf-awg-watchdog stop >/dev/null 2>&1 || true
    /etc/init.d/routewolf-awg-watchdog disable >/dev/null 2>&1 || true
    sed -i '/routewolf-watchdog/d;/routewolf-awg-watchdog/d' /etc/crontabs/root 2>/dev/null || true
    rm -f /etc/init.d/routewolf-watchdog /etc/init.d/routewolf-awg-watchdog
    rm -f /usr/sbin/routewolf-watchdog.sh /usr/sbin/routewolf-awg-watchdog.sh
    rm -f /etc/routewolf/watchdog.conf

    uci -q delete network.wg0
    uci -q delete network.awg0
    uci -q delete network.ovpn0
    /etc/init.d/sing-box stop >/dev/null 2>&1 || true
    uci -q delete sing-box.main
    rm -f /etc/sing-box/config.json
    uci commit sing-box >/dev/null 2>&1 || true
    uci -q delete network.vpn_route
    delete_uci_sections_by_type network wireguard_wg0
    delete_uci_sections_by_type network amneziawg_awg0
    delete_uci_sections_by_name network rule mark0x1
    uci -q delete network.mark0x1
    uci -q delete network.routewolf_mark
    uci -q delete network.routewolf_internal_mark
    uci commit network 2>/dev/null || true

    delete_uci_sections_by_name firewall zone wg
    delete_uci_sections_by_name firewall zone awg
    delete_uci_sections_by_name firewall zone ovpn
    delete_uci_sections_by_name firewall zone singbox
    delete_uci_sections_by_name firewall zone outline
    delete_uci_sections_by_name firewall forwarding wg-lan
    delete_uci_sections_by_name firewall forwarding awg-lan
    delete_uci_sections_by_name firewall forwarding ovpn-lan
    delete_uci_sections_by_name firewall forwarding singbox-lan
    delete_uci_sections_by_name firewall forwarding outline-lan
    uci -q delete openvpn.routewolf
    uci -q delete openvpn.routing_openwrt
    uci commit openvpn 2>/dev/null || true
    uci commit firewall 2>/dev/null || true

    rm -f /etc/routewolf/route.conf
    rm -f /etc/hotplug.d/iface/30-routewolf-route /etc/hotplug.d/net/30-routewolf-route
    /etc/init.d/routewolf-route disable >/dev/null 2>&1 || true
    rm -f /etc/init.d/routewolf-route /usr/sbin/routewolf-route.sh
}

handle_existing_routing_config() {
    detect_existing_routing_config || return 1

    msgc "$C_YELLOW" "Existing routing configuration detected." "Найден существующий конфиг маршрутизации."
    if [ -n "$EXISTING_IFACE" ]; then
        msg "Detected interface: $EXISTING_IFACE" "Найден интерфейс: $EXISTING_IFACE"
    fi
    OLD_VER="$(read_installed_version)"
    if [ -n "$OLD_VER" ]; then
        msg "Installed version: $OLD_VER -> this installer: $PROJECT_VERSION" "Установленная версия: $OLD_VER -> этот установщик: $PROJECT_VERSION"
    else
        msg "Installed version: unknown (set up before version tracking existed) -> this installer: $PROJECT_VERSION" "Установленная версия: неизвестна (установлено до появления учёта версий) -> этот установщик: $PROJECT_VERSION"
    fi
    echo "1) $(prompt "Update project code/lists/commands, keep current VPN config untouched" "Обновить код/списки/команды проекта, VPN-конфиг не трогать") [$(prompt "default" "по умолчанию")]"
    echo "2) $(prompt "Replace old config and create a new one" "Заменить старый конфиг и настроить новый")"
    echo "3) $(prompt "Run diagnostics" "Запустить диагностику")"

    while true; do
        printf "%s" "$(prompt "Select [1]: " "Выберите [1]: ")"
        read -r existing_choice
        existing_choice=${existing_choice:-1}
        case "$existing_choice" in
            1)
                TUNNEL="$EXISTING_TUNNEL"
                [ -z "$TUNNEL" ] && TUNNEL=0
                if [ "$TUNNEL" = singbox-subscription ]; then
                    SUB_MODE=$(cat /etc/routewolf-subscription/mode)
                fi
                if [ "$TUNNEL" != "0" ] && [ "$TUNNEL" != "singbox-subscription" ]; then
                    route_vpn
                    install_routewolf_watchdog
                fi
                msgc "$C_GREEN" "Tunnel setup skipped" "Настройка туннеля пропущена"
                return 0
                ;;
            2)
                REPLACE_TUNNEL=1
                return 1
                ;;
            3)
                run_diagnostics_now
                ;;
            *) msgc "$C_RED" "Choose 1, 2 or 3" "Выберите 1, 2 или 3" ;;
        esac
    done
}



# OpenWrt 24.10 and older use opkg; OpenWrt 25.12 and newer use apk.
# Keep all package operations behind these helpers.
detect_pkg_manager() {
    local release_major
    # Forks such as X-Wrt 26.x can retain OPKG. A single installed manager
    # is authoritative; use release defaults only when both binaries exist.
    if command -v opkg >/dev/null 2>&1 && ! command -v apk >/dev/null 2>&1; then
        PKG_MANAGER=opkg; return 0
    fi
    if command -v apk >/dev/null 2>&1 && ! command -v opkg >/dev/null 2>&1; then
        PKG_MANAGER=apk; return 0
    fi
    release_major=${VERSION_ID:-$(sed -n "s/^DISTRIB_RELEASE=['\"]*\([0-9][0-9]*\)\..*/\1/p" /etc/openwrt_release 2>/dev/null)}
    case "$release_major" in
        23|24) PKG_MANAGER=opkg ;;
        25|26) PKG_MANAGER=apk ;;
        *)
            if command -v apk >/dev/null 2>&1; then PKG_MANAGER=apk; else PKG_MANAGER=opkg; fi
            ;;
    esac
    command -v "$PKG_MANAGER" >/dev/null 2>&1 && return 0
    msgc "$C_RED" "Expected package manager for this build: $PKG_MANAGER (missing)." \
        "Для этой сборки нужен пакетный менеджер $PKG_MANAGER, но он не найден."
    return 1
}


APK_FETCH_READY=0
APK_SAFE_PATH=""
APK_FETCH_MODE=""

apk_first_repo_url() {
    for _repo_file in /etc/apk/repositories.d/distfeeds.list /etc/apk/repositories; do
        [ -f "$_repo_file" ] || continue
        awk 'BEGIN { FS="[[:space:]]+" } /^[[:space:]]*#/ { next } { for (i=1; i<=NF; i++) if ($i ~ /^https?:\/\//) { print $i; exit } }' "$_repo_file"
        return 0
    done
    return 1
}

apk_fetch_test() {
    _fetcher="$1"
    _url="$2"
    _tmp="/tmp/routewolf-apk-fetch-test.$$"
    rm -f "$_tmp"
    case "$_fetcher" in
        native)
            wget -q -T 30 -O "$_tmp" "$_url" >/dev/null 2>&1
            ;;
        uclient)
            /bin/uclient-fetch -q -T 30 -O "$_tmp" "$_url" >/dev/null 2>&1
            ;;
        curl)
            curl -fsSL --connect-timeout 15 --max-time 45 -o "$_tmp" "$_url" >/dev/null 2>&1
            ;;
        *) return 1 ;;
    esac
    _rc=$?
    [ "$_rc" -eq 0 ] && [ -s "$_tmp" ]
    _rc=$?
    rm -f "$_tmp"
    return "$_rc"
}

create_curl_wget_wrapper() {
    mkdir -p /tmp/routewolf-apk-bin || return 1
    cat > /tmp/routewolf-apk-bin/wget <<'ROUTEWOLF_WGET_EOF'
#!/bin/sh
out="-"
timeout="60"
insecure="0"
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -O) shift; out="$1" ;;
        -T) shift; timeout="$1" ;;
        -q|--quiet) ;;
        --no-check-certificate) insecure="1" ;;
        --timeout=*) timeout="${1#*=}" ;;
        --) shift; url="$1"; break ;;
        -*) ;;
        *) url="$1" ;;
    esac
    shift
done
[ -n "$url" ] || exit 2
set -- -fL --connect-timeout "$timeout" --max-time "$timeout"
[ "$insecure" = "1" ] && set -- "$@" -k
if [ "$out" = "-" ]; then
    exec curl "$@" "$url"
else
    exec curl "$@" -o "$out" "$url"
fi
ROUTEWOLF_WGET_EOF
    chmod 755 /tmp/routewolf-apk-bin/wget
}

prepare_apk_fetcher() {
    [ "$APK_FETCH_READY" = "1" ] && return 0

    APK_SAFE_PATH="$PATH"
    _repo_url="$(apk_first_repo_url 2>/dev/null)"
    if [ -z "$_repo_url" ]; then
        APK_FETCH_READY=1
        APK_FETCH_MODE="native"
        return 0
    fi

    if apk_fetch_test native "$_repo_url"; then
        APK_FETCH_READY=1
        APK_FETCH_MODE="native"
        return 0
    fi

    if [ -x /bin/uclient-fetch ] && apk_fetch_test uclient "$_repo_url"; then
        mkdir -p /tmp/routewolf-apk-bin || return 1
        ln -sf /bin/uclient-fetch /tmp/routewolf-apk-bin/wget || return 1
        APK_SAFE_PATH="/tmp/routewolf-apk-bin:$PATH"
        APK_FETCH_READY=1
        APK_FETCH_MODE="uclient-fetch"
        msgc "$C_YELLOW" \
            "The system wget cannot download OpenWrt HTTPS feeds. RouteWolf will use uclient-fetch without changing system files." \
            "Системный wget не может скачать HTTPS-репозитории OpenWrt. RouteWolf временно использует uclient-fetch, не изменяя системные файлы."
        return 0
    fi

    if command -v curl >/dev/null 2>&1 && apk_fetch_test curl "$_repo_url"; then
        create_curl_wget_wrapper || return 1
        APK_SAFE_PATH="/tmp/routewolf-apk-bin:$PATH"
        APK_FETCH_READY=1
        APK_FETCH_MODE="curl"
        msgc "$C_YELLOW" \
            "The system wget is broken. RouteWolf will use a temporary curl-based APK downloader." \
            "Системный wget неисправен. RouteWolf временно использует загрузчик APK на основе curl."
        return 0
    fi

    msgc "$C_RED" \
        "Cannot download an OpenWrt package index over HTTPS with wget, uclient-fetch or curl." \
        "Не удалось скачать индекс пакетов OpenWrt по HTTPS через wget, uclient-fetch или curl."
    msgc "$C_RED" \
        "Check WAN, DNS, date/time and whether wget-nossl shadows /bin/uclient-fetch." \
        "Проверьте WAN, DNS, дату/время и не перекрывает ли wget-nossl системный /bin/uclient-fetch."
    return 1
}

apk_run() {
    prepare_apk_fetcher || return 1
    env PATH="$APK_SAFE_PATH" apk "$@"
}

routewolf_snapshot_root() {
    # Only these stock images were snapshotted. Custom kernels must continue
    # using their own feeds; a model name alone never proves ABI compatibility.
    local board release target arch kernel expected
    board=$(cat /tmp/sysinfo/board_name 2>/dev/null)
    release=$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'.*/\1/p" /etc/openwrt_release)
    target=$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'.*/\1/p" /etc/openwrt_release)
    [ "$release" = 23.05.6 ] || return 1
    case "$board:$target" in
        xiaomi,mi-router-4c:ramips/mt76x8)
            arch=mipsel_24kc; expected=5.15.189-1-eafa93300083631197429f2213697d5b ;;
        xiaomi,miwifi-mini:ramips/mt7620|miwifi-mini:ramips/mt7620)
            arch=mipsel_24kc; expected=5.15.189-1-e9fedb550049b909ee908c1cb2396775 ;;
        xiaomi,aiot-ac2350:ath79/generic)
            arch=mips_24kc; expected=5.15.189-1-08472e4058c44b683bc720c4c463d58c ;;
        *) return 1 ;;
    esac
    kernel=$(opkg status kernel 2>/dev/null | sed -n 's/^Version: //p')
    [ "$kernel" = "$expected" ] || return 1
    [ "$(uname -r)" = 5.15.189 ] || return 1
    opkg print-architecture 2>/dev/null | awk -v arch="$arch" '$2==arch {found=1} END {exit !found}' || return 1
    printf '%s\n' 'https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6'
}

routewolf_snapshot_awg_hash() {
    case "$1" in
        amneziawg-tools_v23.05.6_mips_24kc_ath79_generic.ipk) printf '%s\n' 4b5dddffd8d546509a599fc98e54f021e8b0742ff08114febe637289b8764a50 ;;
        amneziawg-tools_v23.05.6_mipsel_24kc_ramips_mt7620.ipk) printf '%s\n' 125dfb2bbd47788959e37ef8734ecf5d8436f682bb2bf901eced9db24460429c ;;
        amneziawg-tools_v23.05.6_mipsel_24kc_ramips_mt76x8.ipk) printf '%s\n' 125dfb2bbd47788959e37ef8734ecf5d8436f682bb2bf901eced9db24460429c ;;
        kmod-amneziawg_v23.05.6_mips_24kc_ath79_generic.ipk) printf '%s\n' fe629f824ec847bb6b77f7f7782bba43c90e6eec1c98583ded12777178b1da03 ;;
        kmod-amneziawg_v23.05.6_mipsel_24kc_ramips_mt7620.ipk) printf '%s\n' e55a1d4d16df51012e34ab0cf026e8f1c4d38884379f516265b29a7f31463d65 ;;
        kmod-amneziawg_v23.05.6_mipsel_24kc_ramips_mt76x8.ipk) printf '%s\n' 859553439282ce52d0fec17852039e59a795e8db4d5fa94add60bd07d8460699 ;;
        luci-proto-amneziawg_v23.05.6_mips_24kc_ath79_generic.ipk) printf '%s\n' fd319b79229f2c5be3c0b49bcb2207ae02af989ea37723b97804986328c0c900 ;;
        luci-proto-amneziawg_v23.05.6_mipsel_24kc_ramips_mt7620.ipk) printf '%s\n' fd319b79229f2c5be3c0b49bcb2207ae02af989ea37723b97804986328c0c900 ;;
        luci-proto-amneziawg_v23.05.6_mipsel_24kc_ramips_mt76x8.ipk) printf '%s\n' fd319b79229f2c5be3c0b49bcb2207ae02af989ea37723b97804986328c0c900 ;;
        *) return 1 ;;
    esac
}

routewolf_prepare_snapshot() {
    local root feed stage
    root=$(routewolf_snapshot_root) || return 0
    feed=/etc/opkg/distfeeds.conf
    [ -f "$feed" ] || return 0
    stage=$(mktemp /tmp/routewolf-snapshot-feeds.XXXXXX) || return 1
    awk -v root="$root" '
        $1=="src/gz" && $3 ~ /^https:\/\/(downloads.openwrt.org|archive.openwrt.org|mirror-03.infra.openwrt.org)\/releases\/23\.05\.6\// {
            sub(/^https:\/\/[^\/]+\/releases\/23\.05\.6/, root, $3)
        }
        {print}
    ' "$feed" > "$stage" || { rm -f "$stage"; return 1; }
    if ! cmp -s "$feed" "$stage"; then
        [ -f "$feed.before-routewolf-snapshot" ] || cp -p "$feed" "$feed.before-routewolf-snapshot" || { rm -f "$stage"; return 1; }
        cat "$stage" > "$feed" || { rm -f "$stage"; return 1; }
        msg "Using the RouteWolf package snapshot for this OpenWrt 23.05.6 device." \
            "Использую комплект пакетов RouteWolf для этой модели с OpenWrt 23.05.6."
    fi
    rm -f "$stage"
}

routewolf_finish_snapshot() {
    # This is a bounded component mirror, not a replacement for the complete
    # OpenWrt repository. Restore full archive feeds for normal manual opkg use.
    local feed stage
    feed=/etc/opkg/distfeeds.conf
    [ -f "$feed" ] || return 0
    grep -q 'https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6/' "$feed" || return 0
    stage=$(mktemp /tmp/routewolf-snapshot-feeds.XXXXXX) || return 1
    awk '
        $1=="src/gz" {
            sub(/^https:\/\/raw.githubusercontent.com\/dagmagnat\/RouteWolf\/main\/packages\/openwrt-23\.05\.6\//,
                "https://archive.openwrt.org/releases/23.05.6/", $3)
        }
        {print}
    ' "$feed" > "$stage" && cat "$stage" > "$feed"
    local result=$?
    rm -f "$stage"
    return "$result"
}

opkg_update_with_mirrors() {
    (
        feed=/etc/opkg/distfeeds.conf
        [ -f "$feed" ] || { quiet_cmd /tmp/routewolf-pkg-update.log opkg update; exit $?; }
        work=$(mktemp -d /tmp/routewolf-opkg-mirror.XXXXXX) || exit 1
        success=0
        cp -p "$feed" "$work/original" || { rmdir "$work"; exit 1; }
        cleanup_mirror() {
            [ "$success" = 1 ] || cp -p "$work/original" "$feed"
            rm -rf "$work"
            routewolf_finish_snapshot
        }
        trap cleanup_mirror EXIT
        trap 'exit 1' HUP INT TERM
        routewolf_prepare_snapshot || exit 1
        # The archived 23.05 series must work on any board, not only the
        # three devices covered by our bounded component snapshot.
        awk '
            $1=="src/gz" && $3 ~ /^https:\/\/downloads\.openwrt\.org\/releases\/23\.05\.[0-9]+\// {
                sub(/^https:\/\/downloads\.openwrt\.org\//, "https://archive.openwrt.org/", $3)
            }
            {print}
        ' "$feed" > "$work/preferred" || exit 1
        cp "$work/preferred" "$feed" || exit 1
        : > "$work/attempts.log"
        for mirror in preferred downloads.openwrt.org archive.openwrt.org mirror-03.infra.openwrt.org; do
            if [ "$mirror" != preferred ]; then
                # Keep the exact release, architecture and kernel ABI.
                # Custom feeds and snapshot feeds retain their original URLs.
                awk -v host="$mirror" '
                    $1=="src/gz" && $3 ~ /^https:\/\/(downloads\.openwrt\.org|archive\.openwrt\.org|mirror-03\.infra\.openwrt\.org)\/releases\/[0-9]+\.[0-9]+\.[0-9]+\// {
                        sub(/^https:\/\/[^\/]+\//, "https://"host"/", $3)
                    }
                    $1=="src/gz" && $3 ~ /^https:\/\/raw\.githubusercontent\.com\/dagmagnat\/RouteWolf\/main\/packages\/openwrt-23\.05\.6\// {
                        sub(/^https:\/\/raw\.githubusercontent\.com\/dagmagnat\/RouteWolf\/main\/packages\/openwrt-23\.05\.6\//, "https://"host"/releases/23.05.6/", $3)
                    }
                    {print}
                ' "$work/original" > "$work/candidate" || exit 1
                cmp -s "$work/preferred" "$work/candidate" && continue
                cp "$work/candidate" "$feed" || exit 1
                msg "Checking another OpenWrt package source..." "Проверяю другой источник пакетов OpenWrt..."
            fi
            # An unavailable source is recoverable while another mirror works.
            # Keep details in the log; show errors only after all sources fail.
            if quiet_cmd /tmp/routewolf-pkg-update.log opkg update >/dev/null 2>&1; then
                if ! cmp -s "$work/original" "$feed"; then
                    backup="$feed.before-routewolf-mirror"
                    [ -f "$backup" ] || cp -p "$work/original" "$backup" || exit 1
                fi
                success=1
                exit 0
            fi
            cat /tmp/routewolf-pkg-update.log >> "$work/attempts.log" 2>/dev/null || :
        done
        cp "$work/attempts.log" /tmp/routewolf-pkg-update.log
        if ! grep -Fq 'Signature check passed.' /tmp/routewolf-pkg-update.log; then
            msg "No configured OpenWrt package source is available. See /tmp/routewolf-pkg-update.log." \
                "Ни один источник пакетов OpenWrt не доступен. Журнал: /tmp/routewolf-pkg-update.log."
            tail -n 20 /tmp/routewolf-pkg-update.log
        fi
        exit 1
    )
}

pkg_update() {
    detect_pkg_manager || return 1
    case "$PKG_MANAGER" in
        apk) quiet_cmd /tmp/routewolf-pkg-update.log apk_run update ;;
        opkg) opkg_update_with_mirrors ;;
    esac
}

pkg_install() {
    detect_pkg_manager || return 1
    case "$PKG_MANAGER" in
        apk) quiet_cmd /tmp/routewolf-pkg-install.log apk_run add "$@" ;;
        opkg) opkg_package_command install "$@" ;;
    esac
}

pkg_remove() {
    detect_pkg_manager || return 1
    case "$PKG_MANAGER" in
        apk) quiet_cmd /tmp/routewolf-pkg-remove.log apk_run del "$@" ;;
        opkg) quiet_cmd /tmp/routewolf-pkg-remove.log opkg remove "$@" ;;
    esac
}

pkg_is_installed() {
    detect_pkg_manager || return 1
    pkg="$1"
    case "$PKG_MANAGER" in
        apk) apk info -e "$pkg" >/dev/null 2>&1 ;;
        opkg) opkg list-installed | grep -q "^$pkg " ;;
    esac
}

opkg_package_command() {
    (
    trap routewolf_finish_snapshot EXIT
    trap 'exit 1' HUP INT TERM
    routewolf_prepare_snapshot || exit 1
    local action="$1" log
    shift
    log="/tmp/routewolf-pkg-$action.log"
    quiet_cmd "$log" opkg "$action" "$@" && return 0
    if grep -q 'https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/packages/openwrt-23.05.6/' /etc/opkg/distfeeds.conf 2>/dev/null &&
       grep -Eq 'Failed to download|opkg_download:|wget returned' "$log"; then
        routewolf_finish_snapshot || exit 1
        msg "Retrying package download from the complete OpenWrt archive." \
            "Повторяю загрузку пакета из полного архива OpenWrt."
        quiet_cmd "$log" opkg "$action" "$@" && return 0
    fi
    [ "${ROUTEWOLF_OPKG_PARTIAL:-0}" = 1 ] || return 1
    msg "Retrying the OpenWrt package indexes for: $*" "Повторно загружаю индексы OpenWrt для: $*"
    # Even another partial refresh may have recovered the needed feed.
    pkg_update || :
    routewolf_prepare_snapshot || exit 1
    quiet_cmd "$log" opkg "$action" "$@"
    )
}


routewolf_overlay_path() {
    if [ -d /overlay ]; then printf '%s\n' /overlay; else printf '%s\n' /; fi
}

routewolf_free_kb() {
    _rw_mnt="$(routewolf_overlay_path)"
    df -Pk "$_rw_mnt" 2>/dev/null | awk 'NR==2 {print $4+0}'
}

routewolf_total_kb() {
    _rw_mnt="$(routewolf_overlay_path)"
    df -Pk "$_rw_mnt" 2>/dev/null | awk 'NR==2 {print $2+0}'
}

routewolf_tmp_free_kb() {
    df -Pk /tmp 2>/dev/null | awk 'NR==2 {print $4+0}'
}

routewolf_apk_world_has() {
    _rw_pkg="$1"
    [ -f /etc/apk/world ] || return 1
    grep -Eq "^${_rw_pkg}([<>=~].*)?$" /etc/apk/world 2>/dev/null
}

routewolf_apk_world_remove() {
    _rw_pkg="$1"
    [ -f /etc/apk/world ] || return 0
    _rw_tmp="/tmp/routewolf-world.$$"
    cp /etc/apk/world "/tmp/routewolf-world.backup.$$" 2>/dev/null || true
    grep -Ev "^${_rw_pkg}([<>=~].*)?$" /etc/apk/world > "$_rw_tmp" 2>/dev/null || : > "$_rw_tmp"
    cat "$_rw_tmp" > /etc/apk/world || { rm -f "$_rw_tmp"; return 1; }
    rm -f "$_rw_tmp"
}

routewolf_clean_download_cache() {
    rm -rf /tmp/amneziawg /tmp/routewolf-awg-bin /tmp/routewolf-awg-customfeeds.list.* \
        /tmp/awg-openwrt-feed.pem /tmp/awg-openwrt-packages.adb \
        /tmp/routewolf-install.tar.gz /tmp/routewolf.zip 2>/dev/null || true
    rm -f /tmp/amneziawg-install.sh /tmp/routewolf-awg-install.log 2>/dev/null || true
    if [ "${PKG_MANAGER:-}" = "apk" ]; then
        apk cache clean >/dev/null 2>&1 || true
    fi
}

routewolf_safe_cleanup() {
    detect_pkg_manager || return 1
    routewolf_clean_download_cache

    if [ "$PKG_MANAGER" = "apk" ]; then
        # Older RouteWolf builds added nano as a base component. If its install
        # failed, nano can remain in /etc/apk/world and every later `apk add`
        # tries to install it again, filling a small overlay.
        if routewolf_apk_world_has nano || pkg_is_installed nano; then
            msgc "$C_YELLOW" \
                "Removing legacy nano request left by an older RouteWolf installation..." \
                "Удаление старого запроса nano, оставленного предыдущей версией RouteWolf..."
            if ! apk del nano >/tmp/routewolf-cleanup.log 2>&1; then
                routewolf_apk_world_remove nano || return 1
            fi
        fi

        # Remove an unregistered file left by an interrupted extraction only.
        if [ -e /usr/bin/nano ] && ! pkg_is_installed nano; then
            rm -f /usr/bin/nano 2>/dev/null || true
        fi
        apk cache clean >/dev/null 2>&1 || true
    fi

    sync 2>/dev/null || true
    return 0
}

prepare_install_storage() {
    [ "${ROUTEWOLF_STORAGE_READY:-0}" = "1" ] && return 0
    detect_pkg_manager || return 1
    routewolf_clean_download_cache
    _rw_free="$(routewolf_free_kb)"
    _rw_total="$(routewolf_total_kb)"
    _rw_tmp="$(routewolf_tmp_free_kb)"
    [ -n "$_rw_free" ] || _rw_free=0
    [ -n "$_rw_total" ] || _rw_total=0
    [ -n "$_rw_tmp" ] || _rw_tmp=0

    _rw_need_offer=0
    [ "$_rw_free" -lt 3072 ] 2>/dev/null && _rw_need_offer=1
    if [ "$PKG_MANAGER" = "apk" ] && routewolf_apk_world_has nano; then
        _rw_need_offer=1
    fi

    if [ "$_rw_need_offer" = "1" ]; then
        ui_header "$(prompt "Storage preparation" "Подготовка памяти")"
        msg "Overlay free: $((_rw_free/1024)) MB; /tmp free: $((_rw_tmp/1024)) MB" \
            "Свободно в overlay: $((_rw_free/1024)) МБ; свободно в /tmp: $((_rw_tmp/1024)) МБ"
        msg "Old or interrupted package files may cause the next installation to fill the flash." \
            "Старые или прерванные установки пакетов могут снова заполнить flash-память."
        echo "1) $(prompt "Safely clean RouteWolf/package leftovers [default]" "Безопасно очистить остатки RouteWolf/пакетов [по умолчанию]")"
        echo "2) $(prompt "Continue without cleanup" "Продолжить без очистки")"
        echo "3) $(prompt "Exit" "Выйти")"
        ask_same_line "Choice [1]: " "Выбор [1]: " _rw_choice
        _rw_choice=${_rw_choice:-1}
        case "$_rw_choice" in
            1) routewolf_safe_cleanup || return 1 ;;
            2) : ;;
            *) return 1 ;;
        esac
    fi

    _rw_free="$(routewolf_free_kb)"
    [ -n "$_rw_free" ] || _rw_free=0
    if [ "$_rw_free" -lt 1536 ] 2>/dev/null; then
        msgc "$C_RED" \
            "Less than 1.5 MB remains in overlay. Installation is stopped before changing the system." \
            "В overlay осталось меньше 1,5 МБ. Установка остановлена до изменения системы."
        msg "Use: rw cleanup, remove unused packages, or reinstall a clean OpenWrt image." \
            "Используйте: rw cleanup, удалите ненужные пакеты или переустановите чистый образ OpenWrt."
        return 1
    fi

    msgc "$C_GREEN" \
        "Storage is ready: $((_rw_free/1024)) MB free in overlay." \
        "Память подготовлена: в overlay свободно $((_rw_free/1024)) МБ."
    ROUTEWOLF_STORAGE_READY=1
    export ROUTEWOLF_STORAGE_READY
    return 0
}

check_repo() {
    prepare_install_storage || return 1
    ROUTEWOLF_OPKG_PARTIAL=0
    if routewolf_rd03v2_standard; then
        routewolf_rd03v2_standard check
        return $?
    fi
    if routewolf_xwrt_build; then
        routewolf_xwrt_base_ready || {
            msg 'The known X-Wrt build has changed files or missing built-in components. Package feeds were not used.' \
                'В известной сборке X-Wrt изменены файлы или отсутствуют встроенные компоненты. Установка из сторонних репозиториев остановлена.'
            return 1
        }
        routewolf_xwrt_prepare_ca || return 1
        msg 'Verified X-Wrt built-in components are sufficient; no package feed replacement is needed.' \
            'Встроенные компоненты X-Wrt проверены; замена пакетов из другого репозитория не требуется.'
        return 0
    fi
    pkg_update && return 0
    if [ "$PKG_MANAGER" = opkg ]; then
        # opkg retains feeds whose downloads and signature checks succeeded,
        # even when update returns a nonzero count of failed feeds.
        if grep -Fq 'Signature check passed.' /tmp/routewolf-pkg-update.log; then
            ROUTEWOLF_OPKG_PARTIAL=1
            msgc "$C_YELLOW" "Some opkg feeds failed. Continuing with verified indexes. Required packages are still checked when installed." \
                "Часть индексов opkg не скачалась. Продолжаю с проверенными индексами. Обязательные пакеты проверю при установке."
            return 0
        fi
        msgc "$C_YELLOW" "Check access to the feed URLs above and retry opkg update." \
            "Проверьте доступ к URL репозиториев выше и повторите opkg update."
    elif [ "$PKG_MANAGER" = apk ]; then
        msgc "$C_YELLOW" "Check the configured APK repositories and the HTTPS client (wget or uclient-fetch)." \
            "Проверьте репозитории apk и HTTPS-загрузчик (wget или uclient-fetch)."
    fi
    msgc "$C_RED" "Package index update failed on ${OPENWRT_RELEASE:-OpenWrt} ($PKG_MANAGER). Check WAN, DNS and router time." \
        "Не удалось обновить индексы на ${OPENWRT_RELEASE:-OpenWrt} ($PKG_MANAGER). Проверьте WAN, DNS и время на роутере."
    return 1
}

install_routewolf_watchdog() {
    [ "${TUNNEL:-0}" != "0" ] || return 0

    WATCHDOG_TYPE="$TUNNEL"
    WATCHDOG_DEVICE="${VPN_ROUTE_DEV:-}"
    WATCHDOG_UCI_IFACE=""
    WATCHDOG_SERVICE=""

    case "$TUNNEL" in
        wg)
            WATCHDOG_DEVICE='wg0'
            WATCHDOG_UCI_IFACE='wg0'
            WATCHDOG_SERVICE='network'
            uci set network.wg0.auto='1' 2>/dev/null || true
            uci commit network >/dev/null 2>&1 || true
        ;;
        awg)
            WATCHDOG_DEVICE='awg0'
            WATCHDOG_UCI_IFACE='awg0'
            WATCHDOG_SERVICE='network'
            uci set network.awg0.auto='1' 2>/dev/null || true
            uci commit network >/dev/null 2>&1 || true
        ;;
        ovpn)
            WATCHDOG_DEVICE="${OVPN_ROUTE_DEV:-${VPN_ROUTE_DEV:-tun0}}"
            WATCHDOG_UCI_IFACE='OpenVPN'
            WATCHDOG_SERVICE='openvpn'
            /etc/init.d/openvpn enable >/dev/null 2>&1 || true
        ;;
        singbox)
            WATCHDOG_DEVICE="${SINGBOX_ROUTE_DEV:-sbtun0}"
            WATCHDOG_SERVICE='sing-box'
            /etc/init.d/sing-box enable >/dev/null 2>&1 || true
        ;;
        outline)
            WATCHDOG_DEVICE="${OUTLINE_ROUTE_DEV:-outline0}"
            WATCHDOG_SERVICE='sing-box'
            /etc/init.d/sing-box enable >/dev/null 2>&1 || true
        ;;
        *) return 0 ;;
    esac

    mkdir -p /etc/routewolf
    cat > /etc/routewolf/watchdog.conf <<EOF
WATCHDOG_TYPE='$WATCHDOG_TYPE'
WATCHDOG_DEVICE='$WATCHDOG_DEVICE'
WATCHDOG_UCI_IFACE='$WATCHDOG_UCI_IFACE'
WATCHDOG_SERVICE='$WATCHDOG_SERVICE'
WATCHDOG_URL='https://www.youtube.com/generate_204'
WATCHDOG_INTERVAL_MIN='15'
EOF
    chmod 600 /etc/routewolf/watchdog.conf 2>/dev/null || true

    install_runtime_script routewolf-watchdog.sh || return 1

    cat << 'EOF' > /etc/init.d/routewolf-watchdog
#!/bin/sh /etc/rc.common

START=99
STOP=10

start() {
    /usr/sbin/routewolf-watchdog.sh boot >/dev/null 2>&1 &
}

restart() {
    /usr/sbin/routewolf-watchdog.sh restart >/dev/null 2>&1 &
}
EOF
    chmod +x /etc/init.d/routewolf-watchdog

    # Remove the old AWG-only service to avoid two watchdogs fighting each other.
    /etc/init.d/routewolf-awg-watchdog stop >/dev/null 2>&1 || true
    /etc/init.d/routewolf-awg-watchdog disable >/dev/null 2>&1 || true
    rm -f /etc/init.d/routewolf-awg-watchdog

    cat << 'EOF' > /usr/sbin/routewolf-awg-watchdog.sh
#!/bin/sh
# Compatibility alias for older RouteWolf commands.
exec /usr/sbin/routewolf-watchdog.sh "$@"
EOF
    chmod +x /usr/sbin/routewolf-awg-watchdog.sh

    /etc/init.d/routewolf-watchdog enable >/dev/null 2>&1 || true
    touch /etc/crontabs/root 2>/dev/null || true
    sed -i '/routewolf-awg-watchdog/d;/routewolf-watchdog/d' /etc/crontabs/root 2>/dev/null || true
    echo '*/15 * * * * /usr/sbin/routewolf-watchdog.sh check >/dev/null 2>&1' >> /etc/crontabs/root
    echo '* * * * * [ -s /tmp/routewolf-tunnel-unhealthy ] && /usr/sbin/routewolf-watchdog.sh recover >/dev/null 2>&1' >> /etc/crontabs/root
    /etc/init.d/cron enable >/dev/null 2>&1 || true
    /etc/init.d/cron restart >/dev/null 2>&1 || true
    /etc/init.d/routewolf-watchdog restart >/dev/null 2>&1 || true

    msgc "$C_GREEN" \
        "Tunnel watchdog enabled: boot recovery and a check every 15 minutes" \
        "Автоконтроль туннеля включён: восстановление после загрузки и проверка каждые 15 минут"
}

route_vpn () {
    if [ "$TUNNEL" = wg ]; then
        VPN_ROUTE_DEV="wg0"
        VPN_ROUTE_UCI_INTERFACE="wg0"
    elif [ "$TUNNEL" = awg ]; then
        VPN_ROUTE_DEV="awg0"
        VPN_ROUTE_UCI_INTERFACE="awg0"
    elif [ "$TUNNEL" = ovpn ]; then
        VPN_ROUTE_DEV="${OVPN_ROUTE_DEV:-tun0}"
        VPN_ROUTE_GW="${OVPN_ROUTE_GW:-$(ovpn_detect_gateway "$VPN_ROUTE_DEV" | head -n 1)}"
        VPN_ROUTE_UCI_INTERFACE="OpenVPN"
        # Keep a visible OpenWrt interface for LuCI/firewall zone assignment.
        # Do not create the old duplicate ovpn0 interface.
        uci -q delete network.ovpn0
        uci set network.OpenVPN='interface'
        uci set network.OpenVPN.proto='none'
        uci set network.OpenVPN.device="$VPN_ROUTE_DEV"
        uci commit network >/dev/null 2>&1 || true
    elif [ "$TUNNEL" = singbox ]; then
        VPN_ROUTE_DEV="${SINGBOX_ROUTE_DEV:-sbtun0}"
        VPN_ROUTE_UCI_INTERFACE=""
    elif [ "$TUNNEL" = outline ]; then
        VPN_ROUTE_DEV="${OUTLINE_ROUTE_DEV:-outline0}"
        VPN_ROUTE_UCI_INTERFACE=""
    elif [ "$TUNNEL" = tun2socks ]; then
        VPN_ROUTE_DEV="${TUN2SOCKS_ROUTE_DEV:-tun0}"
        VPN_ROUTE_UCI_INTERFACE=""
    else
        return 0
    fi

    case "$VPN_ROUTE_DEV" in
        wg0|wg1)
            VPN_ROUTE_MTU="$(uci -q get network.$VPN_ROUTE_DEV.mtu 2>/dev/null)"
            VPN_ROUTE_MTU="$(routewolf_mtu_or_default "$VPN_ROUTE_MTU" "$DEFAULT_WG_MTU")"
        ;;
        awg0|awg1)
            VPN_ROUTE_MTU="$(uci -q get network.$VPN_ROUTE_DEV.mtu 2>/dev/null)"
            VPN_ROUTE_MTU="$(routewolf_mtu_or_default "$VPN_ROUTE_MTU" "$DEFAULT_AWG_MTU")"
        ;;
        sbtun0|outline0)
            VPN_ROUTE_MTU="${DEFAULT_TUN_MTU:-1280}"
        ;;
        *)
            VPN_ROUTE_MTU=""
        ;;
    esac

    grep -q "99 vpn" /etc/iproute2/rt_tables || echo '99 vpn' >> /etc/iproute2/rt_tables

    # Do NOT create a persistent UCI route here.
    # Older builds created network.vpn_route and then the helper added a second
    # route too. v20 keeps the table owned by routewolf-route.sh only,
    # so there is a single route and fail-open behavior stays predictable.
    uci -q delete network.vpn_route
    uci -q delete network.vpn_route6
    uci -q delete network.vpn_route_internal
    uci -q delete network.vpn_route_blackhole
    uci -q delete network.vpn_route_blackhole6
    uci commit network >/dev/null 2>&1 || true

    mkdir -p /etc/routewolf
    cat << EOF > /etc/routewolf/route.conf
VPN_ROUTE_DEV='$VPN_ROUTE_DEV'
EOF
    if [ -n "${VPN_ROUTE_GW:-}" ]; then
        echo "VPN_ROUTE_GW='$VPN_ROUTE_GW'" >> /etc/routewolf/route.conf
    fi
    if [ -n "${VPN_ROUTE_MTU:-}" ]; then
        echo "VPN_ROUTE_MTU='$VPN_ROUTE_MTU'" >> /etc/routewolf/route.conf
    fi

    cat << 'EOF' > /usr/sbin/routewolf-route.sh
#!/bin/sh

# Maintains the separate "vpn" routing table used only by marked traffic.
# Normal, unmarked internet uses the main routing table and is not changed.
# Default safety mode is FAIL-OPEN: if VPN is missing/down, table vpn is left empty
# and Linux policy routing falls back to the main WAN table. This prevents Android/iOS
# from showing "No internet" when connectivity-check domains are in the routing list.
# Leak-protection/fail-closed can be added later as an explicit optional mode.

[ ! -f /etc/routewolf/route.conf ] && [ -f /etc/domain-routing-route.conf ] && { mkdir -p /etc/routewolf; cp /etc/domain-routing-route.conf /etc/routewolf/route.conf 2>/dev/null || true; }
[ ! -f /etc/routewolf/user.conf ] && [ -f /etc/domain-routing-user.conf ] && { mkdir -p /etc/routewolf; cp /etc/domain-routing-user.conf /etc/routewolf/user.conf 2>/dev/null || true; }
[ -f /etc/routewolf/route.conf ] && . /etc/routewolf/route.conf
[ -f /etc/routewolf/user.conf ] && . /etc/routewolf/user.conf
[ -n "$VPN_ROUTE_DEV" ] || exit 0

apply_runtime_mtu() {
    case "${VPN_ROUTE_MTU:-}" in ''|*[!0-9]*) return 0 ;; esac
    [ "$VPN_ROUTE_MTU" -ge 576 ] 2>/dev/null && [ "$VPN_ROUTE_MTU" -le 9000 ] 2>/dev/null || return 0
    ip link show dev "$VPN_ROUTE_DEV" >/dev/null 2>&1 || return 0
    ip link set dev "$VPN_ROUTE_DEV" mtu "$VPN_ROUTE_MTU" >/dev/null 2>&1 || true
}

TABLE="vpn"
grep -q "99 $TABLE" /etc/iproute2/rt_tables 2>/dev/null || echo "99 $TABLE" >> /etc/iproute2/rt_tables

ensure_rule() {
    # Keep exactly one IPv4 rule at priority 100. Older releases sometimes
    # left an auto-priority rule such as "1: fwmark 0x1 lookup vpn".
    ip rule show 2>/dev/null | awk '/fwmark 0x1(\/0x1)?/ && /lookup (vpn|99)/ {gsub(":", "", $1); if ($1 != 100) print $1}' |     while IFS= read -r old_prio; do
        [ -n "$old_prio" ] && ip rule del priority "$old_prio" >/dev/null 2>&1 || true
    done
    if ! ip rule show 2>/dev/null | grep -Eq '^100:.*fwmark 0x1(/0x1)?.*lookup (vpn|99)'; then
        ip rule del fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || true
        ip rule add fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || return 1
    fi

    if [ "$IPV6_SUPPORT" = "1" ]; then
        ip -6 rule show 2>/dev/null | awk '/fwmark 0x1(\/0x1)?/ && /lookup (vpn|99)/ {gsub(":", "", $1); if ($1 != 100) print $1}' |         while IFS= read -r old_prio; do
            [ -n "$old_prio" ] && ip -6 rule del priority "$old_prio" >/dev/null 2>&1 || true
        done
        if ! ip -6 rule show 2>/dev/null | grep -Eq '^100:.*fwmark 0x1(/0x1)?.*lookup (vpn|99)'; then
            ip -6 rule del fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || true
            ip -6 rule add fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || return 1
        fi
    fi
    return 0
}

fail_open_route() {
    # Remove stale blackhole or stale VPN default routes from earlier versions.
    ip route del blackhole default table "$TABLE" metric 42767 >/dev/null 2>&1 || true
    ip route del default table "$TABLE" >/dev/null 2>&1 || true
    if [ "$IPV6_SUPPORT" = "1" ]; then
        ip -6 route del blackhole default table "$TABLE" metric 42767 >/dev/null 2>&1 || true
        ip -6 route del default table "$TABLE" >/dev/null 2>&1 || true
    fi
}

remove_openvpn_full_tunnel_routes() {
    case "$VPN_ROUTE_DEV" in
        tun*)
            ip route show 2>/dev/null | grep -E "^(0\.0\.0\.0/1|128\.0\.0\.0/1).* dev ${VPN_ROUTE_DEV}( |$)" | while IFS= read -r route_line; do
                ip route del $route_line >/dev/null 2>&1 || true
            done
        ;;
    esac
}

detect_openvpn_gateway_runtime() {
    dev="$1"
    [ -n "$dev" ] || return 1

    ip route show 0.0.0.0/1 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0
    ip route show 128.0.0.0/1 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0
    ip route show default 2>/dev/null | awk -v d="$dev" '$2=="via" && $0 ~ " dev " d "( |$)" {print $3; exit}' | grep -m1 . && return 0

    # Preferred fallback: first host of the current connected tun subnet.
    # This avoids stale gateways after OpenVPN reconnects into another pool
    # (e.g. 10.28.0.3/22 -> 10.28.4.5/22 means gateway must become 10.28.4.1).
    ip -4 route show dev "$dev" scope link 2>/dev/null | awk 'NR==1 {split($1,n,"/"); split(n[1],o,"."); if (o[1] != "" && o[2] != "" && o[3] != "") {print o[1]"."o[2]"."o[3]"."(o[4]+1); exit}}' | grep -m1 . && return 0

    ip -4 addr show dev "$dev" 2>/dev/null | awk '/ inet / {split($2,a,"/"); split(a[1],o,"."); if (o[1] != "" && o[2] != "" && o[3] != "") {print o[1]"."o[2]"."o[3]".1"; exit}}'
}

persist_openvpn_gateway_runtime() {
    dev="$1"
    gw="$2"
    [ -n "$dev" ] || return 0
    [ -n "$gw" ] || return 0
    conf="/etc/routewolf/route.conf"
    tmp="/tmp/routewolf-route.conf.$$"
    {
        echo "VPN_ROUTE_DEV='$dev'"
        echo "VPN_ROUTE_GW='$gw'"
        if [ -f "$conf" ]; then
            grep -v -E '^(VPN_ROUTE_DEV|VPN_ROUTE_GW)=' "$conf" 2>/dev/null || true
        fi
    } > "$tmp"
    mv "$tmp" "$conf" 2>/dev/null || true
}

use_vpn_route() {
    # Always remove the old fail-closed blackhole before installing a working VPN route.
    ip route del blackhole default table "$TABLE" metric 42767 >/dev/null 2>&1 || true
    remove_openvpn_full_tunnel_routes

    case "$VPN_ROUTE_DEV" in
        tun*)
            # Re-detect every run. OpenVPN may reconnect and receive a different
            # tun subnet/gateway; a stale VPN_ROUTE_GW breaks policy routing.
            RUNTIME_GW="$(detect_openvpn_gateway_runtime "$VPN_ROUTE_DEV" | head -n 1)"
            GW="${RUNTIME_GW:-${VPN_ROUTE_GW:-}}"

            if [ -n "$GW" ] && ip route replace default via "$GW" dev "$VPN_ROUTE_DEV" table "$TABLE" metric 10 >/dev/null 2>&1; then
                [ "$GW" = "$VPN_ROUTE_GW" ] || persist_openvpn_gateway_runtime "$VPN_ROUTE_DEV" "$GW"
            elif ip link show dev "$VPN_ROUTE_DEV" 2>/dev/null | grep -q POINTOPOINT; then
                # No gateway could be determined, but the device is point-to-point.
                # A next hop is NOT required on a NOARP p2p link: "default dev tunX"
                # is exactly what we already do for wg/awg below, and it is correct.
                # Failing open here was the old bug: OpenVPN "dev tun" almost always
                # lands in this branch, so the vpn table was wiped and nothing routed.
                ip route replace default dev "$VPN_ROUTE_DEV" table "$TABLE" scope link metric 10 >/dev/null 2>&1 || {
                    ip route del default table "$TABLE" >/dev/null 2>&1 || true
                    return 1
                }
            else
                # Genuinely ambiguous: no gateway AND not point-to-point. Fail open.
                ip route del default table "$TABLE" >/dev/null 2>&1 || true
                return 1
            fi
        ;;
        *)
            ip route replace default dev "$VPN_ROUTE_DEV" table "$TABLE" scope link metric 10 >/dev/null 2>&1 || return 1
        ;;
    esac

    if [ "$IPV6_SUPPORT" = "1" ]; then
        ip -6 route del blackhole default table "$TABLE" metric 42767 >/dev/null 2>&1 || true
        ip -6 route replace default dev "$VPN_ROUTE_DEV" table "$TABLE" metric 10 >/dev/null 2>&1 || true
    fi
    return 0
}

ensure_rule || exit 1
if [ "$(cat /tmp/routewolf-tunnel-unhealthy 2>/dev/null)" = "$VPN_ROUTE_DEV" ]; then
    fail_open_route
    # Clear stale IPv6 defaults too, even if IPv6 was disabled after the outage.
    ip -6 route del default table "$TABLE" >/dev/null 2>&1 || true
    exit 0
fi
apply_runtime_mtu

i=0
while [ "$i" -lt 30 ]; do
    if ip link show dev "$VPN_ROUTE_DEV" >/dev/null 2>&1; then
        if ip link show dev "$VPN_ROUTE_DEV" | grep -q "UP"; then
            use_vpn_route && exit 0
        fi
    fi
    i=$((i + 1))
    sleep 1
done

fail_open_route
exit 0
EOF
    chmod +x /usr/sbin/routewolf-route.sh

    cat << 'EOF' > /usr/sbin/routewolf-status.sh
#!/bin/sh

[ ! -f /etc/routewolf/route.conf ] && [ -f /etc/domain-routing-route.conf ] && { mkdir -p /etc/routewolf; cp /etc/domain-routing-route.conf /etc/routewolf/route.conf 2>/dev/null || true; }
[ ! -f /etc/routewolf/user.conf ] && [ -f /etc/domain-routing-user.conf ] && { mkdir -p /etc/routewolf; cp /etc/domain-routing-user.conf /etc/routewolf/user.conf 2>/dev/null || true; }
[ -f /etc/routewolf/route.conf ] && . /etc/routewolf/route.conf
[ -f /etc/routewolf/user.conf ] && . /etc/routewolf/user.conf

echo "=== RouteWolf v41 status ==="
echo "VPN_ROUTE_DEV=${VPN_ROUTE_DEV:-not set}"
echo "VPN_ROUTE_GW=${VPN_ROUTE_GW:-not set}"
echo "IPV6_SUPPORT=${IPV6_SUPPORT:-0}"
echo "DOMAINS_URL=${DOMAINS_URL:-not set}"
echo "IPV4_URL=${IPV4_URL:-not set}"
echo ""
echo "=== main default route, unaffected by this project ==="
ip route show default 2>/dev/null || true
echo ""
echo "=== vpn policy route ==="
ip rule show 2>/dev/null | grep -E "fwmark 0x1|lookup vpn" || true
ip route show table vpn 2>/dev/null || true
echo ""
echo "=== vpn interface ==="
[ -n "$VPN_ROUTE_DEV" ] && ip addr show dev "$VPN_ROUTE_DEV" 2>/dev/null || echo "No VPN route device configured"
echo ""
echo "=== lists ==="
ls -lah /tmp/dnsmasq.d/domains.lst /tmp/lst/ipv4.lst /tmp/lst/ipv6.lst 2>/dev/null || true
echo ""
echo "=== firewall DNS redirect ==="
uci show firewall 2>/dev/null | grep -E "routewolf_force_dns|src_dport='53'|dest_port='53'|dest_ip" || true
echo ""
echo "=== firewall marks ==="
nft list ruleset 2>/dev/null | grep -E "vpn_domains|vpn_subnets|mark_domains|mark_subnet" -n || true
echo ""
echo "=== quick checks ==="
echo "If table vpn shows blackhole default, it is stale from older builds: run /usr/sbin/routewolf-route.sh."
echo "If mark counters stay at 0 while opening a site from LAN, the client is probably using DoH/Private DNS/cache or not going through br-lan."
EOF
    chmod +x /usr/sbin/routewolf-status.sh

    install_runtime_script routewolf-healthcheck.sh || return 1

    cat << 'EOF' > /etc/init.d/routewolf-route
#!/bin/sh /etc/rc.common

START=98

start() {
    /usr/sbin/routewolf-route.sh >/dev/null 2>&1 &
}
EOF
    chmod +x /etc/init.d/routewolf-route
    /etc/init.d/routewolf-route enable

    cat << 'EOF' > /etc/hotplug.d/iface/30-routewolf-route
#!/bin/sh

case "$ACTION" in
    ifup|ifupdate|add) /usr/sbin/routewolf-route.sh >/dev/null 2>&1 & ;;
esac
case "$ACTION" in
    ifup|ifupdate)
        [ ! -x /usr/sbin/routewolf-watchdog.sh ] ||
            /usr/sbin/routewolf-watchdog.sh wan-up "$INTERFACE" >/dev/null 2>&1 &
        ;;
    ifdown)
        [ ! -x /usr/sbin/routewolf-watchdog.sh ] ||
            /usr/sbin/routewolf-watchdog.sh wan-down >/dev/null 2>&1 &
        ;;
esac
EOF
    chmod +x /etc/hotplug.d/iface/30-routewolf-route
    cp /etc/hotplug.d/iface/30-routewolf-route /etc/hotplug.d/net/30-routewolf-route

    /etc/init.d/routewolf-route start
}

add_mark() {
    # Policy routing is restored by /usr/sbin/routewolf-route.sh at boot and
    # on interface hotplug. Do not create a UCI `config rule` here: several
    # OpenWrt 24/25 builds reject that section with `uci: Invalid argument`.
    grep -qE '^[[:space:]]*99[[:space:]]+vpn([[:space:]]|$)' /etc/iproute2/rt_tables 2>/dev/null ||         echo '99 vpn' >> /etc/iproute2/rt_tables

    # Remove obsolete UCI rules from older releases so netifd cannot create a
    # duplicate rule with another priority.
    delete_uci_sections_by_name network rule mark0x1
    uci -q delete network.mark0x1
    uci -q delete network.routewolf_mark
    uci commit network >/dev/null 2>&1 || true

    printf "\033[32;1mConfigure RouteWolf runtime policy rule\033[0m\n"
    if [ -x /usr/sbin/routewolf-route.sh ]; then
        /usr/sbin/routewolf-route.sh >/tmp/routewolf-mark.log 2>&1 || {
            tail -n 20 /tmp/routewolf-mark.log 2>/dev/null || true
            return 1
        }
    else
        ip rule del fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || true
        ip rule add fwmark 0x1/0x1 table 99 priority 100 >/dev/null 2>&1 || return 1
    fi

    ip rule show 2>/dev/null | grep -Eq '^100:.*fwmark 0x1(/0x1)?.*lookup (vpn|99)' || return 1
    ip route del blackhole default table vpn metric 42767 >/dev/null 2>&1 || true
    return 0
}

replace_tunnel_if_requested() {
    if [ "${REPLACE_TUNNEL:-0}" = 1 ]; then
        cleanup_existing_routing_config || exit 1
        REPLACE_TUNNEL=0
    fi
}

add_tunnel() {
    local proxy_allowed=0
    clear_screen
    if [ "$FORCE_REINSTALL" = "1" ]; then
        echo "Forced reinstall requested / Запрошена принудительная переустановка"
        REPLACE_TUNNEL=1
    elif handle_existing_routing_config; then
        return
    fi
    clear_screen
    ui_header "$(prompt "Select a tunnel" "Выберите туннель")"
    if routewolf_proxy_ram_sufficient; then
        proxy_allowed=1
    else
        msgc "$C_YELLOW" "Below 64 MiB of RAM: AmneziaWG, WireGuard and OpenVPN are available." \
            "Меньше 64 МиБ RAM. Доступны AmneziaWG, WireGuard и OpenVPN."
    fi
    if is_ru; then
        printf "1) %bAmneziaWG / Amnezia WireGuard%b     %b[работает]%b\n" "$C_GREEN" "$C_RESET" "$C_GREEN" "$C_RESET"
        printf "2) %bWireGuard%b                         %b[работает]%b\n" "$C_GREEN" "$C_RESET" "$C_GREEN" "$C_RESET"
        printf "3) %bOpenVPN%b                           %b[тестируется]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
        if [ "$proxy_allowed" = 1 ]; then
            printf "4) %bSing-box%b                          %b[VLESS и подписки]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
            printf "5) %bOutline%b                           %b[тестовый режим, статический ss://]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
        fi
        printf "6) %bОтмена / выход%b\n" "$C_RED" "$C_RESET"
        printf "7) %bПропустить настройку туннеля%b\n" "$C_YELLOW" "$C_RESET"
    else
        printf "1) %bAmneziaWG / Amnezia WireGuard%b     %b[active]%b\n" "$C_GREEN" "$C_RESET" "$C_GREEN" "$C_RESET"
        printf "2) %bWireGuard%b                         %b[active]%b\n" "$C_GREEN" "$C_RESET" "$C_GREEN" "$C_RESET"
        printf "3) %bOpenVPN%b                           %b[testing]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
        if [ "$proxy_allowed" = 1 ]; then
            printf "4) %bSing-box%b                          %b[VLESS and subscriptions]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
            printf "5) %bOutline%b                           %b[test mode, static ss://]%b\n" "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
        fi
        printf "6) %bCancel / exit%b\n" "$C_RED" "$C_RESET"
        printf "7) %bSkip tunnel setup%b\n" "$C_YELLOW" "$C_RESET"
    fi

    while true; do
        printf "%s" "$(prompt "Choice [1]: " "Выбор [1]: ")"
        read -r TUNNEL || return 1
        TUNNEL=${TUNNEL:-1}
        case "$TUNNEL" in
            1) TUNNEL=awg; break ;;
            2) TUNNEL=wg; break ;;
            3) TUNNEL=ovpn; break ;;
            4|5)
                require_proxy_ram || continue
                if [ "$TUNNEL" = 4 ]; then TUNNEL=singbox; else TUNNEL=outline; fi
                break
                ;;
            6) msgc "$C_RED" "Cancelled" "Отменено"; exit 1 ;;
            7) msgc "$C_YELLOW" "Skip tunnel setup" "Настройка туннеля пропущена"; TUNNEL=0; break ;;
            *) msgc "$C_RED" "Choose a displayed option." "Выберите один из показанных вариантов." ;;
        esac
    done

    # APK can replace dnsmasq in one transaction before a VPN uses more RAM.
    if [ "$PKG_MANAGER" = apk ]; then dnsmasqfull || return 1; fi

    if [ "$TUNNEL" != singbox ]; then
        replace_tunnel_if_requested
    fi

    if [ "$TUNNEL" = 'wg' ]; then
        msgc "$C_GREEN" "Configure WireGuard" "Настройка WireGuard"
        if pkg_is_installed wireguard-tools; then
            msgc "$C_GREEN" "WireGuard is already installed" "WireGuard уже установлен"
        else
            msgc "$C_BLUE" "Installing WireGuard..." "Установка WireGuard..."
            pkg_install wireguard-tools kmod-wireguard || return 1
        fi

        route_vpn

        ask_line "Enter the private key (from [Interface]):" "Введите PrivateKey (из [Interface]):" WG_PRIVATE_KEY

        while true; do
            ask_line "Enter internal IP address with subnet, example 192.168.100.5/24 (from [Interface]):" "Введите внутренний IP-адрес с маской, пример 192.168.100.5/24 (из [Interface]):" WG_IP
            if echo "$WG_IP" | egrep -oq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]+$'; then
                break
            else
                msgc "$C_RED" "This IP is not valid. Please repeat" "IP указан неверно. Повторите ввод"
            fi
        done

        ask_line "Enter the public key (from [Peer]):" "Введите PublicKey (из [Peer]):" WG_PUBLIC_KEY
        ask_line "If use PresharedKey, Enter this (from [Peer]). If your don't use leave blank:" "Если используется PresharedKey, введите его; иначе оставьте пустым:" WG_PRESHARED_KEY
        ask_line "Enter Endpoint host without port (Domain or IP) (from [Peer]):" "Введите Endpoint host без порта (домен или IP) (из [Peer]):" WG_ENDPOINT

        ask_line "Enter Endpoint host port (from [Peer]) [51820]:" "Введите Endpoint port (из [Peer]) [51820]:" WG_ENDPOINT_PORT
        WG_ENDPOINT_PORT=${WG_ENDPOINT_PORT:-51820}
        if [ "$WG_ENDPOINT_PORT" = '51820' ]; then
            echo $WG_ENDPOINT_PORT
        fi
        
        uci set network.wg0=interface
        uci set network.wg0.proto='wireguard'
        uci set network.wg0.private_key=$WG_PRIVATE_KEY
        uci set network.wg0.listen_port='51820'
        uci set network.wg0.addresses=$WG_IP
        WG_MTU="$(routewolf_mtu_or_default "$WG_MTU" "$DEFAULT_WG_MTU")"
        uci set network.wg0.mtu="$WG_MTU"

        if ! uci show network | grep -q wireguard_wg0; then
            uci add network wireguard_wg0
        fi
        uci set network.@wireguard_wg0[0]=wireguard_wg0
        uci set network.@wireguard_wg0[0].name='wg0_client'
        uci set network.@wireguard_wg0[0].public_key=$WG_PUBLIC_KEY
        uci set network.@wireguard_wg0[0].preshared_key=$WG_PRESHARED_KEY
        uci set network.@wireguard_wg0[0].route_allowed_ips='0'
        uci set network.@wireguard_wg0[0].persistent_keepalive='25'
        uci set network.@wireguard_wg0[0].endpoint_host=$WG_ENDPOINT
        uci set network.@wireguard_wg0[0].allowed_ips='0.0.0.0/0'
        uci set network.@wireguard_wg0[0].endpoint_port=$WG_ENDPOINT_PORT
        uci commit
    fi

    if [ "$TUNNEL" = 'ovpn' ]; then
        configure_openvpn_menu || {
            msgc "$C_RED" "OpenVPN setup cancelled" "Настройка OpenVPN отменена"
            TUNNEL=0
        }
    fi

    if [ "$TUNNEL" = 'singbox' ]; then
        configure_singbox_menu || {
            msgc "$C_RED" "Sing-box setup cancelled" "Настройка Sing-box отменена"
            return 1
        }
    fi

    if [ "$TUNNEL" = 'outline' ]; then
        configure_outline_menu || {
            msgc "$C_RED" "Outline setup cancelled" "Настройка Outline отменена"
            TUNNEL=0
        }
    fi

    if [ "$TUNNEL" = 'wgForYoutube' ]; then
        add_internal_wg Wireguard
    fi

    if [ "$TUNNEL" = 'awgForYoutube' ]; then
        add_internal_wg AmneziaWG
    fi

    if [ "$TUNNEL" = 'awg' ]; then
        msgc "$C_GREEN" "Configure Amnezia WireGuard" "Настройка Amnezia WireGuard"

        awg_choose_profile_mode

        ask_same_line "Paste full AmneziaWG config now? (y/n) [y]: " "Вставить полный конфиг AmneziaWG? (y/n) [y]: " PASTE_AWG_CONFIG
        PASTE_AWG_CONFIG=${PASTE_AWG_CONFIG:-y}
        if [ "$PASTE_AWG_CONFIG" = "y" ] || [ "$PASTE_AWG_CONFIG" = "Y" ]; then
            AWG_CFG_TMP="/tmp/awg-client.conf"
            read_multiline_config "$AWG_CFG_TMP"
            if ! parse_awg_config_file "$AWG_CFG_TMP"; then
                rm -f "$AWG_CFG_TMP"
                return 1
            fi
            rm -f "$AWG_CFG_TMP"
        else
            ask_line "Enter the private key (from [Interface]):" "Введите PrivateKey (из [Interface]):" AWG_PRIVATE_KEY
            while true; do
                ask_line "Enter internal IP address with subnet, example 192.168.100.5/24 (Address from [Interface]):" "Введите внутренний IP-адрес с маской, пример 192.168.100.5/24 (Address из [Interface]):" AWG_IP
                if echo "$AWG_IP" | egrep -oq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]+$'; then break; else msgc "$C_RED" "This IP is not valid. Please repeat" "IP указан неверно. Повторите ввод"; fi
            done
            ask_line "Enter DNS value [optional] (from [Interface]):" "Введите DNS [необязательно] (из [Interface]):" AWG_DNS
            ask_line "Enter MTU [1280 recommended for Smart TV/YouTube]:" "Введите MTU [1280 рекомендуется для Smart TV/YouTube]:" AWG_MTU
            ask_line "Enter Jc value (from [Interface]):" "Введите Jc (из [Interface]):" AWG_JC
            ask_line "Enter Jmin value (from [Interface]):" "Введите Jmin (из [Interface]):" AWG_JMIN
            ask_line "Enter Jmax value (from [Interface]):" "Введите Jmax (из [Interface]):" AWG_JMAX
            ask_line "Enter S1 value (from [Interface]):" "Введите S1 (из [Interface]):" AWG_S1
            ask_line "Enter S2 value (from [Interface]):" "Введите S2 (из [Interface]):" AWG_S2
            ask_line "Enter H1 value (from [Interface]):" "Введите H1 (из [Interface]):" AWG_H1
            ask_line "Enter H2 value (from [Interface]):" "Введите H2 (из [Interface]):" AWG_H2
            ask_line "Enter H3 value (from [Interface]):" "Введите H3 (из [Interface]):" AWG_H3
            ask_line "Enter H4 value (from [Interface]):" "Введите H4 (из [Interface]):" AWG_H4
            awg_ask_optional_config
            ask_line "Enter the public key (from [Peer]):" "Введите PublicKey (из [Peer]):" AWG_PUBLIC_KEY
            ask_line "If use PresharedKey, enter it; otherwise leave blank:" "Если используется PresharedKey, введите его; иначе оставьте пустым:" AWG_PRESHARED_KEY
            ask_line "Enter Endpoint host without port (Domain or IP) (from [Peer]):" "Введите Endpoint host без порта (домен или IP) (из [Peer]):" AWG_ENDPOINT
            ask_line "Enter Endpoint host port (from [Peer]) [51820]:" "Введите Endpoint port (из [Peer]) [51820]:" AWG_ENDPOINT_PORT
            AWG_ENDPOINT_PORT=${AWG_ENDPOINT_PORT:-51820}
            ask_line "Enter AllowedIPs [0.0.0.0/0]:" "Введите AllowedIPs [0.0.0.0/0]:" AWG_ALLOWED_IPS
            AWG_ALLOWED_IPS=${AWG_ALLOWED_IPS:-0.0.0.0/0}
            ask_line "Enter PersistentKeepalive [25]:" "Введите PersistentKeepalive [25]:" AWG_KEEPALIVE
            AWG_KEEPALIVE=${AWG_KEEPALIVE:-25}
        fi

        if [ -z "$AWG_PRIVATE_KEY" ] || [ -z "$AWG_IP" ] || [ -z "$AWG_PUBLIC_KEY" ] || [ -z "$AWG_ENDPOINT" ]; then
            msgc "$C_RED" "Required AmneziaWG values are missing. Check pasted config." "Не хватает обязательных значений AmneziaWG. Проверьте вставленный конфиг."
            exit 1
        fi
        AWG_ALLOWED_IPS=${AWG_ALLOWED_IPS:-0.0.0.0/0}
        AWG_KEEPALIVE=${AWG_KEEPALIVE:-25}
        awg_resolve_profile_version || return 1
        install_awg_packages || return 1
        route_vpn

        uci set network.awg0=interface
        uci set network.awg0.proto='amneziawg'
        uci set network.awg0.private_key="$AWG_PRIVATE_KEY"
        uci set network.awg0.listen_port='51820'
        uci set network.awg0.addresses="$AWG_IP"
        AWG_MTU="$(routewolf_mtu_or_default "$AWG_MTU" "$DEFAULT_AWG_MTU")"
        uci set network.awg0.mtu="$AWG_MTU"
        if [ -n "$AWG_DNS" ]; then
            uci -q delete network.awg0.dns
            OLD_IFS="$IFS"
            IFS=','
            for dns_server in $AWG_DNS; do
                IFS="$OLD_IFS"
                dns_server=$(echo "$dns_server" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
                [ -n "$dns_server" ] && uci add_list network.awg0.dns="$dns_server"
                IFS=','
            done
            IFS="$OLD_IFS"
        fi

        uci set network.awg0.awg_jc="$AWG_JC"
        uci set network.awg0.awg_jmin="$AWG_JMIN"
        uci set network.awg0.awg_jmax="$AWG_JMAX"
        uci set network.awg0.awg_s1="$AWG_S1"
        uci set network.awg0.awg_s2="$AWG_S2"
        uci set network.awg0.awg_h1="$AWG_H1"
        uci set network.awg0.awg_h2="$AWG_H2"
        uci set network.awg0.awg_h3="$AWG_H3"
        uci set network.awg0.awg_h4="$AWG_H4"
        awg_apply_optional_config awg0 || return 1

        if ! uci show network | grep -q amneziawg_awg0; then
            uci add network amneziawg_awg0
        fi

        uci set network.@amneziawg_awg0[0]=amneziawg_awg0
        uci set network.@amneziawg_awg0[0].name='awg0_client'
        uci set network.@amneziawg_awg0[0].public_key="$AWG_PUBLIC_KEY"
        uci set network.@amneziawg_awg0[0].preshared_key="$AWG_PRESHARED_KEY"
        uci set network.@amneziawg_awg0[0].route_allowed_ips='0'
        uci set network.@amneziawg_awg0[0].persistent_keepalive="$AWG_KEEPALIVE"
        uci set network.@amneziawg_awg0[0].endpoint_host="$AWG_ENDPOINT"
        uci set network.@amneziawg_awg0[0].allowed_ips="$AWG_ALLOWED_IPS"
        uci set network.@amneziawg_awg0[0].endpoint_port="$AWG_ENDPOINT_PORT"
        uci commit

    fi

    if [ "${TUNNEL:-0}" != "0" ] && [ "$TUNNEL" != "singbox-subscription" ]; then
        install_routewolf_watchdog
    fi

}

install_dnsmasq_full_apk() {
    local memory status
    if routewolf_rd03v2_standard; then
        routewolf_rd03v2_standard install
        return $?
    fi
    memory=$(awk '/^MemAvailable:/ {print $2; exit}' /proc/meminfo)
    if [ "${memory:-0}" -lt 8192 ]; then
        msgc "$C_RED" "Less than 8 MiB RAM available for dnsmasq-full. Free memory and rerun the installer." \
            "Для установки dnsmasq-full доступно менее 8 МиБ RAM. Освободите память и запустите установщик снова."
        return 1
    fi

    # ADCDS pins dnsmasq in the world file. Adding its unversioned name lets
    # dnsmasq-full satisfy that dependency in the same APK transaction.
    # Download the replacement first while the old resolver is still running.
    set -- dnsmasq-full
    if routewolf_rd03v2_repo >/dev/null && grep -q '^dnsmasq=' /etc/apk/world; then
        set -- --cache-packages --cache-predownload dnsmasq dnsmasq-full
    fi
    if pkg_install "$@"; then return 0; else status=$?; fi
    if [ "$status" -eq 137 ] || grep -qw Killed /tmp/routewolf-pkg-install.log 2>/dev/null; then
        msgc "$C_RED" "APK was killed while replacing dnsmasq. Check the kernel log for an out-of-memory event and verify DNS/DHCP before retrying." \
            "APK прерван при замене dnsmasq. Проверьте в журнале ядра, хватило ли RAM, и убедитесь, что DNS/DHCP работает, прежде чем повторять установку."
    else
        msgc "$C_RED" "APK could not install dnsmasq-full. Check /tmp/routewolf-pkg-install.log." \
            "APK не смог установить dnsmasq-full. Проверьте /tmp/routewolf-pkg-install.log."
    fi
    return "$status"
}

dnsmasqfull() {
    if routewolf_rd05_build; then
        if dnsmasq --version 2>/dev/null | grep -Eq '(^|[[:space:]])nftset([[:space:]]|$)'; then
            return 0
        fi
        routewolf_rd05_install dns
    elif pkg_is_installed dnsmasq-full; then
        msgc "$C_GREEN" "dnsmasq-full is already installed" "dnsmasq-full уже установлен"
    elif routewolf_xwrt_base_ready; then
        msg 'The verified X-Wrt dnsmasq already supports nftset; keeping the built-in binary.' \
            'Штатный dnsmasq проверенной X-Wrt поддерживает nftset; оставляю встроенный пакет.'
    else
        msgc "$C_BLUE" "Installing dnsmasq-full" "Установка dnsmasq-full"
        detect_pkg_manager || return 1
        if [ "$PKG_MANAGER" = "apk" ]; then
            install_dnsmasq_full_apk || return 1
        else
            cd /tmp/ || return 1
            opkg_package_command download dnsmasq-full || {
                msgc "$C_RED" "Failed to download dnsmasq-full. Check internet, DNS and package repository." "Не удалось скачать dnsmasq-full. Проверьте интернет, DNS и репозиторий пакетов."
                return 1
            }
            # OPKG may report unresolved dependencies even when simulation returns zero.
            if ! quiet_cmd /tmp/routewolf-dnsmasq-preflight.log opkg --noaction install dnsmasq-full --cache /tmp/ ||
                grep -Eq 'Collected errors:|Cannot satisfy|cannot find dependency' /tmp/routewolf-dnsmasq-preflight.log; then
                msgc "$C_RED" "Cannot install dnsmasq-full with the configured repositories. The current DNS service was kept." \
                    "Не удаётся установить dnsmasq-full из настроенных репозиториев. Текущая служба DNS сохранена."
                return 1
            fi
            pkg_remove dnsmasq && pkg_install dnsmasq-full --cache /tmp/ || {
                msgc "$C_RED" "Failed to replace dnsmasq with dnsmasq-full." "Не удалось заменить dnsmasq на dnsmasq-full."
                return 1
            }
            if [ -f /etc/config/dhcp-opkg ]; then
                cp /etc/config/dhcp /etc/config/dhcp-old 2>/dev/null || true
                msgc "$C_YELLOW" "New package config saved as /etc/config/dhcp-opkg; current /etc/config/dhcp was kept unchanged." "Новый конфиг пакета сохранён как /etc/config/dhcp-opkg; текущий /etc/config/dhcp оставлен без замены."
            fi
        fi
    fi
}
dnsmasqconfdir() {
    if ! uci -q show dhcp.@dnsmasq[0] >/dev/null 2>&1; then
        msgc "$C_RED" "dnsmasq section was not found in /etc/config/dhcp" "Секция dnsmasq не найдена в /etc/config/dhcp"
        return 1
    fi

    if uci -q get dhcp.@dnsmasq[0].confdir 2>/dev/null | grep -q /tmp/dnsmasq.d; then
        msgc "$C_GREEN" "dnsmasq confdir is already set" "dnsmasq confdir уже настроен"
    else
        [ -z "$(uci changes dhcp)" ] || {
            msg "Save pending DNS changes first." "Сначала сохраните ожидающие изменения DNS."
            return 1
        }
        msgc "$C_BLUE" "Setting dnsmasq confdir" "Настройка dnsmasq confdir"
        uci set dhcp.@dnsmasq[0].confdir='/tmp/dnsmasq.d' || return 1
        uci commit dhcp || return 1
    fi
}
remove_forwarding() {
    if [ ! -z "$forward_id" ]; then
        while uci -q delete firewall.@forwarding[$forward_id]; do :; done
    fi
}

add_zone() {
    if [ "$TUNNEL" = "0" ] || [ "$TUNNEL" = singbox-subscription ]; then
        printf "\033[32;1mZone setting skipped\033[0m\n"
        return 0
    fi

    zone_name="$TUNNEL"
    zone_network=""
    zone_device=""

    case "$TUNNEL" in
        wg)
            zone_network="wg0"
        ;;
        awg)
            zone_network="awg0"
        ;;
        ovpn)
            zone_name="ovpn"
            zone_network="OpenVPN"
            VPN_ROUTE_DEV="${VPN_ROUTE_DEV:-${OVPN_ROUTE_DEV:-tun0}}"
            # Ensure LuCI shows OpenVPN as assigned to firewall zone ovpn.
            uci -q delete network.ovpn0
            uci set network.OpenVPN='interface'
            uci set network.OpenVPN.proto='none'
            uci set network.OpenVPN.device="$VPN_ROUTE_DEV"
            uci commit network >/dev/null 2>&1 || true
        ;;
        singbox)
            zone_device="${VPN_ROUTE_DEV:-${SINGBOX_ROUTE_DEV:-sbtun0}}"
        ;;
        outline)
            zone_name="outline"
            zone_device="${VPN_ROUTE_DEV:-${OUTLINE_ROUTE_DEV:-outline0}}"
        ;;
        *)
            zone_device="${VPN_ROUTE_DEV:-tun0}"
        ;;
    esac

    # Find existing zone by name, otherwise create one. Then force-correct its options.
    zone_id=$(uci show firewall 2>/dev/null | sed -n "s/^firewall\.@zone\[\([0-9]*\)\]\.name='${zone_name}'.*/\1/p" | head -n 1)
    if [ -z "$zone_id" ]; then
        printf "\033[32;1mCreate zone\033[0m\n"
        uci add firewall zone >/dev/null
        zone_ref="firewall.@zone[-1]"
    else
        printf "\033[32;1mZone already exists, fixing options\033[0m\n"
        zone_ref="firewall.@zone[$zone_id]"
    fi

    uci set "$zone_ref.name=$zone_name"
    uci set "$zone_ref.forward=REJECT"
    uci set "$zone_ref.output=ACCEPT"
    uci set "$zone_ref.input=REJECT"
    uci set "$zone_ref.masq=1"
    uci set "$zone_ref.mtu_fix=1"
    uci set "$zone_ref.family=ipv4"
    uci -q delete "$zone_ref.network"
    uci -q delete "$zone_ref.device"
    if [ -n "$zone_network" ]; then
        uci add_list "$zone_ref.network=$zone_network"
    elif [ -n "$zone_device" ]; then
        uci set "$zone_ref.device=$zone_device"
    fi
    uci commit firewall

    # Keep only one forwarding for the active tunnel zone.
    delete_uci_sections_by_name firewall forwarding "$zone_name-lan"
    if ! uci show firewall 2>/dev/null | grep -q "\.src='lan'" || ! uci show firewall 2>/dev/null | grep -q "\.dest='${zone_name}'"; then
        printf "\033[32;1mConfigured forwarding\033[0m\n"
        uci add firewall forwarding >/dev/null
        uci set firewall.@forwarding[-1]=forwarding
        uci set firewall.@forwarding[-1].name="$zone_name-lan"
        uci set firewall.@forwarding[-1].src='lan'
        uci set firewall.@forwarding[-1].dest="$zone_name"
        uci set firewall.@forwarding[-1].family='ipv4'
        uci commit firewall
    else
        printf "\033[32;1mForwarding already configured\033[0m\n"
    fi
}

show_manual() {
    if [ "$TUNNEL" = tun2socks ]; then
        printf "\033[42;1mZone for tun2socks configured. But you need to set up the tunnel yourself.\033[0m\n"
        echo "Use this manual: https://cli.co/VNZISEM"
    elif [ "$TUNNEL" = ovpn ]; then
        printf "\033[42;1mOpenVPN routing configured. If you used manual mode, make sure the OpenVPN tunnel is up.\033[0m\n"
        printf "\033[42;1mМаршрутизация OpenVPN настроена. Если был ручной режим, убедитесь, что OpenVPN-туннель поднят.\033[0m\n"
    elif [ "$TUNNEL" = outline ]; then
        msgc "$C_GREEN"             "Outline is running as a Shadowsocks client through outline0; only RouteWolf lists use it."             "Outline работает как клиент Shadowsocks через outline0; через него идут только списки RouteWolf."
    fi
}

add_set() {
    # Recreate project domain set/rule idempotently. This prevents fw4 errors like
    # "set vpn_domains: File exists" after previous broken installs or manual tests.
    delete_uci_sections_by_name firewall ipset vpn_domains
    delete_uci_sections_by_name firewall rule mark_domains

    msgc "$C_GREEN" "Create domain nft set and mark rule" "Создание nft-набора доменов и правила маркировки"
    uci add firewall ipset >/dev/null
    uci set firewall.@ipset[-1].name='vpn_domains'
    uci set firewall.@ipset[-1].match='dst_ip'

    uci add firewall rule >/dev/null
    uci set firewall.@rule[-1]=rule
    uci set firewall.@rule[-1].name='mark_domains'
    uci set firewall.@rule[-1].src='lan'
    uci set firewall.@rule[-1].dest='*'
    uci set firewall.@rule[-1].proto='all'
    uci set firewall.@rule[-1].ipset='vpn_domains'
    uci set firewall.@rule[-1].set_mark='0x1'
    uci set firewall.@rule[-1].target='MARK'
    uci set firewall.@rule[-1].family='ipv4'
    uci commit firewall
}

add_dns_resolver() {
    echo "Configure DNSCrypt2 or Stubby? It does matter if your ISP is spoofing DNS requests"
    DISK=$(df -m / | awk 'NR==2{ print $2 }')
    if [[ "$DISK" -lt 32 ]]; then 
        printf "\033[31;1mYour router a disk have less than 32MB. It is not recommended to install DNSCrypt, it takes 10MB\033[0m\n"
    fi
    echo "Select:"
    echo "1) No [Default]"
    echo "2) DNSCrypt2 (10.7M)"
    echo "3) Stubby (36K)"

    while true; do
    read -r -p '' DNS_RESOLVER
        case $DNS_RESOLVER in 

        1) 
            echo "Skiped"
            break
            ;;

        2)
            DNS_RESOLVER=DNSCRYPT
            break
            ;;

        3) 
            DNS_RESOLVER=STUBBY
            break
            ;;

        *)
            echo "Choose from the following options"
            ;;
        esac
    done

    if [ "$DNS_RESOLVER" = 'DNSCRYPT' ]; then
        if pkg_is_installed dnscrypt-proxy2; then
            printf "\033[32;1mDNSCrypt2 already installed\033[0m\n"
        else
            printf "\033[32;1mInstalled dnscrypt-proxy2\033[0m\n"
            pkg_install dnscrypt-proxy2
            if grep -q "# server_names" /etc/dnscrypt-proxy2/dnscrypt-proxy.toml; then
                sed -i "s/^# server_names =.*/server_names = [\'google\', \'cloudflare\', \'scaleway-fr\', \'yandex\']/g" /etc/dnscrypt-proxy2/dnscrypt-proxy.toml
            fi

            printf "\033[32;1mDNSCrypt restart\033[0m\n"
            service dnscrypt-proxy restart
            printf "\033[32;1mDNSCrypt needs to load the relays list. Please wait\033[0m\n"
            sleep 30

            if [ -f /etc/dnscrypt-proxy2/relays.md ]; then
                uci set dhcp.@dnsmasq[0].noresolv="1"
                uci -q delete dhcp.@dnsmasq[0].server
                uci add_list dhcp.@dnsmasq[0].server="127.0.0.53#53"
                uci add_list dhcp.@dnsmasq[0].server='/use-application-dns.net/'
                uci commit dhcp
                
                printf "\033[32;1mDnsmasq restart\033[0m\n"

                /etc/init.d/dnsmasq restart
            else
                printf "\033[31;1mDNSCrypt not download list on /etc/dnscrypt-proxy2. Repeat install DNSCrypt by script.\033[0m\n"
            fi
    fi

    fi

    if [ "$DNS_RESOLVER" = 'STUBBY' ]; then
        printf "\033[32;1mConfigure Stubby\033[0m\n"

        if pkg_is_installed stubby; then
            printf "\033[32;1mStubby already installed\033[0m\n"
        else
            printf "\033[32;1mInstalled stubby\033[0m\n"
            pkg_install stubby

            printf "\033[32;1mConfigure Dnsmasq for Stubby\033[0m\n"
            uci set dhcp.@dnsmasq[0].noresolv="1"
            uci -q delete dhcp.@dnsmasq[0].server
            uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#5453"
            uci add_list dhcp.@dnsmasq[0].server='/use-application-dns.net/'
            uci commit dhcp

            printf "\033[32;1mDnsmasq restart\033[0m\n"

            /etc/init.d/dnsmasq restart
        fi
    fi
}

add_packages() {
    # RouteWolf no longer installs editors or download utilities as mandatory
    # components. Normal OpenWrt images already provide the shell tools needed
    # by the installer, and extra packages can exhaust a 16 MB flash.
    prepare_install_storage || return 1
    if routewolf_rd03v2_standard; then
        routewolf_rd03v2_standard install
        return $?
    fi

    if routewolf_rd05_build && ! awg_installed_generation >/dev/null 2>&1; then
        routewolf_rd05_install awg || return 1
    fi

    if [ -x /bin/uclient-fetch ] || command -v uclient-fetch >/dev/null 2>&1 ||        command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1; then
        msgc "$C_GREEN"             "No additional base packages are required."             "Дополнительные базовые пакеты не требуются."
        return 0
    fi

    msgc "$C_RED"         "No downloader is available. A standard OpenWrt uclient-fetch installation is required."         "Не найден загрузчик. Требуется штатный uclient-fetch из OpenWrt."
    return 1
}


ensure_lan_dns_redirect() {
    # Force ordinary LAN DNS (TCP/UDP 53) to the router so dnsmasq can fill nftsets.
    # This does not affect DoH/DoT; users must disable Private DNS/Secure DNS in browsers/devices.
    LAN_IP=$(uci -q get network.lan.ipaddr 2>/dev/null)
    [ -z "$LAN_IP" ] && LAN_IP="192.168.1.1"

    delete_uci_sections_by_name firewall redirect routewolf_force_dns

    uci add firewall redirect >/dev/null
    uci set firewall.@redirect[-1].name='routewolf_force_dns'
    uci set firewall.@redirect[-1].src='lan'
    uci add_list firewall.@redirect[-1].proto='tcp'
    uci add_list firewall.@redirect[-1].proto='udp'
    uci set firewall.@redirect[-1].src_dport='53'
    uci set firewall.@redirect[-1].target='DNAT'
    uci set firewall.@redirect[-1].dest_ip="$LAN_IP"
    uci set firewall.@redirect[-1].dest_port='53'
    uci set firewall.@redirect[-1].family='ipv4'
    uci commit firewall
    echo "LAN DNS redirect enabled / DNS LAN перенаправляется на роутер: $LAN_IP:53"
}

install_diagnostics_script() {
    mkdir -p /usr/sbin
    cat << 'EOF' > /usr/sbin/routewolf-diagnose.sh
#!/bin/sh

# RouteWolf diagnostics. This command does not change ordinary WAN routing.
# It prints enough information to paste into an issue/chat for troubleshooting.

RED='\033[31;1m'; GREEN='\033[32;1m'; YELLOW='\033[33;1m'; BLUE='\033[34;1m'; RESET='\033[0m'
ok() { printf "%bOK%b: %s\n" "$GREEN" "$RESET" "$*"; }
warn() { printf "%bWARN%b: %s\n" "$YELLOW" "$RESET" "$*"; }
bad() { printf "%bERROR%b: %s\n" "$RED" "$RESET" "$*"; }
section() { printf "\n%b=== %s ===%b\n" "$BLUE" "$1" "$RESET"; }

[ -f /etc/routewolf/route.conf ] && . /etc/routewolf/route.conf
[ -f /etc/routewolf/user.conf ] && . /etc/routewolf/user.conf

section "RouteWolf diagnostics"
echo "Version: v44-low-flash-safe"
echo "Date: $(date 2>/dev/null)"
echo "Model: $(ubus call system board 2>/dev/null | jsonfilter -e '@.model' 2>/dev/null || cat /tmp/sysinfo/model 2>/dev/null)"
echo "OpenWrt: $(ubus call system board 2>/dev/null | jsonfilter -e '@.release.description' 2>/dev/null)"

section "Detected tunnel"
DETECTED=""
DEV="${VPN_ROUTE_DEV:-}"
if [ -z "$DEV" ] && [ "$(uci -q get network.awg0.proto 2>/dev/null)" = "amneziawg" ]; then DEV="awg0"; fi
if [ -z "$DEV" ] && [ "$(uci -q get network.wg0.proto 2>/dev/null)" = "wireguard" ]; then DEV="wg0"; fi
if [ -z "$DEV" ] && ip link show sbtun0 >/dev/null 2>&1; then DEV="sbtun0"; fi
if [ -z "$DEV" ]; then DEV=$(ip -o link show 2>/dev/null | awk -F': ' '$2 ~ /^tun[0-9]/ {print $2; exit}'); fi
VPN_ROUTE_DEV="$DEV"

case "$DEV" in
    awg0) DETECTED="AmneziaWG" ;;
    wg0) DETECTED="WireGuard" ;;
    sbtun0) DETECTED="Sing-box" ;;
    tun*) DETECTED="OpenVPN" ;;
    *) DETECTED="unknown" ;;
esac

echo "Detected type: $DETECTED"
echo "Route device: ${DEV:-not found}"
[ -n "$DEV" ] && ip addr show dev "$DEV" 2>/dev/null || warn "VPN route device not found"

case "$DEV" in
    awg0)
        if command -v awg >/dev/null 2>&1; then
            awg show 2>/dev/null | grep -E 'interface:|peer:|endpoint|latest handshake|transfer|allowed ips' || true
            awg show 2>/dev/null | grep -q 'latest handshake' && ok "AmneziaWG has handshake" || warn "No AmneziaWG handshake shown"
        else
            bad "awg command not found"
        fi
        ;;
    wg0)
        if command -v wg >/dev/null 2>&1; then
            wg show 2>/dev/null | grep -E 'interface:|peer:|endpoint|latest handshake|transfer|allowed ips' || true
            wg show 2>/dev/null | grep -q 'latest handshake' && ok "WireGuard has handshake" || warn "No WireGuard handshake shown"
        else
            bad "wg command not found"
        fi
        ;;
    sbtun0)
        pidof sing-box >/dev/null 2>&1 && ok "sing-box process is running" || bad "sing-box process is not running"
        command -v sing-box >/dev/null 2>&1 && sing-box version 2>/dev/null | head -n 2 || true
        [ -f /etc/sing-box/config.json ] && sing-box check -c /etc/sing-box/config.json 2>/tmp/routewolf-singbox-check.log && ok "sing-box config check OK" || warn "sing-box config check failed or config missing; see /tmp/routewolf-singbox-check.log"
        ;;
    tun*)
        pidof openvpn >/dev/null 2>&1 && ok "OpenVPN process is running" || warn "OpenVPN process is not running"
        uci show openvpn 2>/dev/null | sed -n '1,20p'
        ;;
esac

LAN_IP="$(uci -q get network.lan.ipaddr 2>/dev/null)"
[ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"

section "Normal WAN internet"
ip route show default 2>/dev/null || true
case "$DEV" in
    tun*)
        if ip route show 2>/dev/null | grep -E "^(0\.0\.0\.0/1|128\.0\.0\.0/1).* dev ${DEV}( |$)" >/dev/null; then
            bad "OpenVPN full-tunnel /1 routes found in main table. Add route-nopull/pull-filter or run /usr/sbin/routewolf-route.sh"
        else
            ok "No OpenVPN full-tunnel /1 routes in main table"
        fi
    ;;
esac
if ping -c 2 -W 2 1.1.1.1 >/tmp/routewolf-ping.log 2>&1; then ok "Ping 1.1.1.1 works"; else bad "Ping 1.1.1.1 failed"; cat /tmp/routewolf-ping.log; fi
if nslookup openwrt.org "$LAN_IP" >/tmp/routewolf-nslookup-wan.log 2>&1; then ok "Router DNS works through $LAN_IP"; else bad "Router DNS failed through $LAN_IP"; cat /tmp/routewolf-nslookup-wan.log; fi

section "Router resources"
uptime 2>/dev/null || true
free -m 2>/dev/null || free 2>/dev/null || true
df -h / /tmp 2>/dev/null || df -h / 2>/dev/null || true
echo "Load command: /usr/sbin/routewolf-load.sh"

section "Lists and dnsmasq"
ls -lah /tmp/dnsmasq.d/domains.lst /tmp/lst/ipv4.lst /tmp/lst/ipv6.lst 2>/dev/null || true
if [ -s /tmp/dnsmasq.d/domains.lst ]; then
    DOM_LINES=$(wc -l < /tmp/dnsmasq.d/domains.lst)
    [ "$DOM_LINES" -ge 5 ] && ok "Domain list exists: $DOM_LINES lines" || bad "Domain list is too small: $DOM_LINES lines. Run /etc/init.d/routewolf start and check GitHub raw list."
else
    bad "Domain list is missing or empty"
fi
if [ -s /tmp/lst/ipv4.lst ]; then
    IPV4_LINES=$(wc -l < /tmp/lst/ipv4.lst)
    [ "$IPV4_LINES" -ge 5 ] && ok "IPv4 CIDR list exists: $IPV4_LINES lines" || bad "IPv4 CIDR list is too small: $IPV4_LINES lines"
    grep -q '^203\.0\.113\.0/24$' /tmp/lst/ipv4.lst 2>/dev/null && bad "IPv4 list contains example TEST-NET 203.0.113.0/24. Replace it with real GitHub list."
else
    warn "IPv4 CIDR list is missing or empty"
fi
if dnsmasq --test >/tmp/routewolf-dnsmasq-test.log 2>&1; then ok "dnsmasq syntax OK"; else bad "dnsmasq test failed"; cat /tmp/routewolf-dnsmasq-test.log; fi
uci show dhcp 2>/dev/null | grep -E "dnsmasq.d|filter_aaaa" || true

section "Policy routing"
if [ -x /etc/init.d/routewolf-route ] && [ -x /usr/sbin/routewolf-route.sh ]; then
    ok "Policy rule persistence is provided by RouteWolf init/hotplug"
else
    bad "RouteWolf route restore service is missing; run: rw repair"
fi
ip rule show 2>/dev/null | grep -Eq '^100:.*fwmark 0x1(/0x1)?.*lookup (vpn|99)' &&     ok "Runtime fwmark rule is present at priority 100" || bad "Runtime fwmark rule is missing or has a stale priority"
ip rule show 2>/dev/null | grep -E 'fwmark 0x1|lookup vpn' || true
VPN_TABLE=$(ip route show table vpn 2>/dev/null)
printf '%s\n' "$VPN_TABLE"
echo "$VPN_TABLE" | grep -q 'blackhole' && bad "blackhole route found in table vpn; old broken fail-closed route must be removed"
if [ -n "$DEV" ] && ip link show dev "$DEV" 2>/dev/null | grep -q 'UP'; then
    echo "$VPN_TABLE" | grep -q "dev $DEV" && ok "table vpn routes marked traffic to $DEV" || bad "table vpn does not route to $DEV"
else
    [ -z "$VPN_TABLE" ] && ok "VPN device is down/missing and table vpn is empty: fail-open OK" || warn "VPN device is down/missing but table vpn is not empty"
fi

section "Firewall/nft marks"
nft list ruleset 2>/tmp/routewolf-nft.err | grep -E 'vpn_domains|vpn_subnets|mark_domains|mark_subnet|routewolf_force_dns' -n || warn "No RouteWolf nft/firewall rules shown"
if nft list set inet fw4 vpn_domains >/tmp/routewolf-vpn-domains-set 2>/dev/null; then
    ok "nft set vpn_domains exists"
    head -n 40 /tmp/routewolf-vpn-domains-set
else
    bad "nft set vpn_domains does not exist"
fi
if nft list set inet fw4 vpn_subnets >/tmp/routewolf-vpn-subnets-set 2>/dev/null; then
    ok "nft set vpn_subnets exists"
    head -n 20 /tmp/routewolf-vpn-subnets-set
else
    warn "nft set vpn_subnets does not exist or IPv4 CIDR list was not applied"
fi

section "YouTube route test"
YOUTUBE_IP=$(nslookup youtube.com "$LAN_IP" 2>/tmp/routewolf-youtube-nslookup.log | awk '/^Address: / && $2 ~ /^[0-9.]+$/ {print $2; exit}')
if [ -n "$YOUTUBE_IP" ]; then
    ok "youtube.com resolved by router to $YOUTUBE_IP"
    nft list set inet fw4 vpn_domains 2>/dev/null | grep -q "$YOUTUBE_IP" && ok "youtube.com IP is in vpn_domains" || warn "youtube.com IP is not visible in vpn_domains yet"
    echo "table vpn route for marked traffic:"
    ip route show table vpn 2>/dev/null || true
    if ip route show table vpn 2>/dev/null | grep -q "dev ${DEV}"; then
        ok "marked traffic uses table vpn through $DEV"
    else
        warn "table vpn does not show $DEV for marked traffic"
    fi
else
    bad "Could not resolve youtube.com through router DNS ($LAN_IP)"
    cat /tmp/routewolf-youtube-nslookup.log 2>/dev/null
fi

section "Android TV / YouTube DNS path"
if uci show firewall 2>/dev/null | grep -q "name='routewolf_force_dns'"; then
    ok "LAN DNS interception is enabled; ordinary TCP/UDP DNS is forced through router dnsmasq"
else
    warn "LAN DNS interception is disabled. Android TV or another client with hardcoded DNS may bypass dnsmasq and miss vpn_domains. Optional fix: rw dns on"
fi
check_tv_domain() {
    host="$1"
    ip="$(nslookup "$host" "$LAN_IP" 2>/dev/null | awk '/^Address: / && $2 ~ /^[0-9.]+$/ {print $2; exit}')"
    if [ -z "$ip" ]; then
        warn "$host did not resolve through router DNS"
        return
    fi
    if nft list set inet fw4 vpn_domains 2>/dev/null | grep -Fq "$ip"; then
        ok "$host -> $ip is present in vpn_domains"
    else
        warn "$host -> $ip is not visible in vpn_domains yet"
    fi
}
check_tv_domain www.youtube.com
check_tv_domain youtubei.googleapis.com
check_tv_domain i.ytimg.com
check_tv_domain redirector.googlevideo.com

section "LAN / Wi-Fi notes"
echo "LAN IP: $LAN_IP"
echo "LAN device: $(uci -q get network.lan.device 2>/dev/null)"
echo "Firewall LAN zone:"
uci show firewall 2>/dev/null | grep -E "zone.*name='lan'|network='lan'|network=.*lan" | head -n 20
MARK_LINES=$(nft list ruleset 2>/dev/null | grep -E 'mark_domains|mark_subnet' || true)
echo "$MARK_LINES"
echo "$MARK_LINES" | grep -q 'packets 0' && warn "Mark counters include 0 packets. Open YouTube from a LAN client and run diagnostics again. If still 0, client may use Private DNS/DoH or not pass through LAN zone."

section "Recommended repair commands"
echo "Update lists:          /etc/init.d/routewolf start"
echo "Repair route:          /usr/sbin/routewolf-route.sh"
echo "Restart firewall/DNS:  /etc/init.d/firewall restart; /etc/init.d/dnsmasq restart"
echo "Full status:           /usr/sbin/routewolf-status.sh"
echo "Paste this whole diagnostics output when asking for help."
EOF
    chmod +x /usr/sbin/routewolf-diagnose.sh
}

run_diagnostics_now() {
    install_diagnostics_script
    /usr/sbin/routewolf-diagnose.sh
    pause_screen
}

install_management_commands() {
    mkdir -p /usr/sbin
    install_diagnostics_script

    cat << 'EOF' > /usr/sbin/routewolf-fetch.sh
#!/bin/sh
# Download data over verified HTTPS with a per-process file-size limit.
set -u
url=${1:-}; out=${2:-}; limit=${3:-2097152}
case "$url" in https://*) ;; *) echo 'HTTPS URL required' >&2; exit 2 ;; esac
case "$limit" in ''|*[!0-9]*) exit 2 ;; esac
[ "$limit" -ge 1 ] && [ "$limit" -le 2097152 ] || exit 2
[ -n "$out" ] || exit 2
blocks=$(((limit + 511) / 512))
check_file() { [ -s "$out" ] && [ "$(wc -c <"$out")" -le "$limit" ]; }
rm -f "$out"
if command -v curl >/dev/null 2>&1; then
    if (ulimit -f "$blocks"; exec curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 8 --max-time 75 --retry 1 --max-filesize "$limit" "$url" -o "$out") && check_file; then exit 0; fi
    rm -f "$out"
fi
if [ -x /bin/uclient-fetch ]; then
    if (ulimit -f "$blocks"; exec /bin/uclient-fetch -T 30 -O "$out" "$url") && check_file; then exit 0; fi
    rm -f "$out"
fi
echo 'Verified HTTPS download failed; current configuration retained' >&2
exit 1
EOF
    chmod +x /usr/sbin/routewolf-fetch.sh

    cat << 'EOF' > /usr/sbin/routewolf-update.sh
#!/bin/sh
# Older rw commands forwarded the literal subcommand as the first argument.
[ "${1:-}" != update ] || shift
[ "$#" -gt 0 ] || set -- check
exec /usr/sbin/routewolf-stable-update.sh "$@"
EOF
    chmod +x /usr/sbin/routewolf-update.sh

    cat << 'EOF' > /usr/sbin/routewolf-apply.sh
#!/bin/sh
LOG="${1:-/tmp/routewolf-apply.log}"
if /etc/init.d/routewolf start >"$LOG" 2>&1; then rc=0; else rc=$?; fi
tail -n 40 "$LOG" 2>/dev/null || true
exit "$rc"
EOF
    chmod +x /usr/sbin/routewolf-apply.sh

    cat << 'EOF' > /usr/sbin/routewolf-purge.sh
#!/bin/sh
# Clear stale temporary DNS/nft state and re-apply RouteWolf. Does not delete saved user config.
set +e
echo "Purging RouteWolf runtime state..."
rm -f /tmp/dnsmasq.d/domains.lst /tmp/dnsmasq.d/domains.lst.new /tmp/dnsmasq.d/domains.raw       /tmp/lst/ipv4.lst /tmp/lst/ipv4.lst.new /tmp/lst/ipv4.raw       /tmp/lst/ipv6.lst /tmp/lst/ipv6.lst.new /tmp/lst/ipv6.raw 2>/dev/null || true
for set in vpn_domains vpn_subnets vpn_domains6 vpn_subnets6; do
    nft flush set inet fw4 "$set" >/dev/null 2>&1 || true
done
/etc/init.d/dnsmasq stop >/dev/null 2>&1 || true
/etc/init.d/firewall restart >/dev/null 2>&1 || true
/etc/init.d/dnsmasq start >/dev/null 2>&1 || true
/usr/sbin/routewolf-apply.sh /tmp/routewolf-purge-apply.log
EOF
    chmod +x /usr/sbin/routewolf-purge.sh

    cat << 'EOF' > /usr/sbin/routewolf-youtube.sh
#!/bin/sh
# YouTube/Smart TV diagnostics. Usage: routewolf-youtube.sh [TV_IP]
TV_IP="$1"
LAN_IP="$(uci -q get network.lan.ipaddr 2>/dev/null)"; [ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"
echo "=== RouteWolf YouTube/TV diagnostics ==="
echo "LAN DNS: $LAN_IP"
[ -n "$TV_IP" ] && echo "TV/STB IP: $TV_IP" || echo "TV/STB IP: not provided"
echo
if [ -n "$TV_IP" ]; then
    echo "--- route from TV to common IPs ---"
    ip route get 8.8.8.8 from "$TV_IP" 2>/dev/null || true
    ip route get 1.1.1.1 from "$TV_IP" 2>/dev/null || true
    echo
fi
echo "--- DNS/domain checks ---"
for d in youtube.com www.youtube.com tv.youtube.com youtubei.googleapis.com androidtvwatsonfe-pa.googleapis.com i.ytimg.com yt3.ggpht.com redirector.googlevideo.com manifest.googlevideo.com googlevideo.com gvt1.com; do
    ip="$(nslookup "$d" "$LAN_IP" 2>/dev/null | awk '/^Address: / && $2 ~ /^[0-9.]+$/ {print $2; exit}')"
    printf '%-45s %s
' "$d" "${ip:-NO_A_RECORD}"
    if [ -n "$ip" ]; then
        nft list set inet fw4 vpn_domains 2>/dev/null | grep -Fq "$ip" && echo "  OK: $ip is in vpn_domains" || echo "  WARN: $ip is not visible in vpn_domains yet"
        ip route get "$ip" 2>/dev/null | sed 's/^/  router route: /'
    fi
done
echo
echo "--- IPv6 / AAAA mode ---"
uci -q get dhcp.@dnsmasq[0].filter_aaaa 2>/dev/null | awk '{print "filter_aaaa=" $0}' || echo "filter_aaaa is not set"
nslookup youtube.com "$LAN_IP" 2>/dev/null | grep -E 'Address: .*:' >/dev/null && echo "WARN: AAAA answers are visible" || echo "OK/unknown: no AAAA shown by this nslookup"
echo

echo "--- VPN MTU ---"
[ -f /etc/routewolf/route.conf ] && . /etc/routewolf/route.conf 2>/dev/null || true
[ -n "$VPN_ROUTE_DEV" ] && echo "VPN_ROUTE_DEV=$VPN_ROUTE_DEV VPN_ROUTE_MTU=${VPN_ROUTE_MTU:-unset}"
[ -n "$VPN_ROUTE_DEV" ] && ip link show dev "$VPN_ROUTE_DEV" 2>/dev/null | awk '/mtu/ {for(i=1;i<=NF;i++) if($i=="mtu") print "runtime_mtu="$(i+1)}'
for d in wg0 awg0; do uci -q get network.$d.mtu 2>/dev/null | awk -v dev="$d" '{print dev" uci_mtu="$0}'; done
echo
echo "--- DNS interception ---"
uci show firewall 2>/dev/null | grep -A10 -B1 "name='routewolf_force_dns'" || echo "DNS interception is OFF. Try: rw dns on"
echo
echo "--- nft marks ---"
nft list ruleset 2>/dev/null | grep -E 'mark_domains|mark_subnet|vpn_domains|vpn_subnets' -n | head -n 80 || true
echo
echo "To capture real TV domains:"
if [ -n "$TV_IP" ]; then
    echo "  tcpdump -i br-lan -n -vvv host $TV_IP and port 53"
else
    echo "  tcpdump -i br-lan -n -vvv host TV_IP and port 53"
fi
EOF
    chmod +x /usr/sbin/routewolf-youtube.sh

    cp "$SCRIPT_DIR/routewolf-uninstall.sh" /usr/sbin/routewolf-uninstall.sh || return 1
    chmod +x /usr/sbin/routewolf-uninstall.sh

    cat << 'EOF' > /usr/sbin/routewolf-diagnose-update.sh
#!/bin/sh
/usr/sbin/routewolf-diagnose.sh "$@"
EOF
    chmod +x /usr/sbin/routewolf-diagnose-update.sh

    cat << 'EOF' > /usr/sbin/routewolf-load.sh
#!/bin/sh
# Lightweight resource/load snapshot for weak OpenWrt routers.
echo "=== RouteWolf load check ==="
date 2>/dev/null || true
echo

echo "=== uptime / load average ==="
uptime 2>/dev/null || true
echo

echo "=== memory ==="
free -m 2>/dev/null || free 2>/dev/null || true
echo

echo "=== flash ==="
df -h / /tmp 2>/dev/null || df -h 2>/dev/null || true
echo

echo "=== RouteWolf lists ==="
wc -l /tmp/dnsmasq.d/domains.lst /tmp/lst/ipv4.lst /tmp/lst/ipv6.lst 2>/dev/null || true
ls -lh /tmp/dnsmasq.d/domains.lst /tmp/lst/ipv4.lst /tmp/lst/ipv6.lst 2>/dev/null || true
echo

echo "=== vpn policy route ==="
ip rule show 2>/dev/null | grep -E 'fwmark|lookup vpn' || true
ip route show table vpn 2>/dev/null || true
echo

echo "=== nft counters ==="
nft list ruleset 2>/dev/null | grep -E 'mark_domains|mark_subnet|vpn_domains|vpn_subnets' -n | head -n 40 || true
echo

echo "=== related processes ==="
ps 2>/dev/null | grep -Ei 'dnsmasq|openvpn|awg|wireguard|sing-box|routewolf-route|RouteWolf|routewolf|domain-routing' | grep -v grep || true
echo

echo "=== top snapshot ==="
(top -bn1 2>/dev/null || top -n 1 2>/dev/null) | head -n 20 || true
EOF
    chmod +x /usr/sbin/routewolf-load.sh

    cat << 'SBE' > /usr/sbin/routewolf-singbox-update.sh
#!/bin/sh
# RouteWolf lightweight Sing-box source updater.
# Reads /etc/routewolf/singbox.conf. Secret URLs are never printed in full.
CONF="/etc/routewolf/singbox.conf"
[ -f "$CONF" ] || { echo "No Sing-box source configured. Use: rw singbox set-url or rw singbox set-link"; exit 1; }
. "$CONF" 2>/dev/null || true
[ -n "$SINGBOX_SOURCE_VALUE" ] || { echo "Sing-box source is empty"; exit 1; }

mask_secret() {
    case "$1" in
        vless://*) echo "vless://***" ;;
        http://*|https://*) printf '%s\n' "$1" | sed 's#\(https\{0,1\}://[^/]*/\).*#\1***#' ;;
        *) echo "***" ;;
    esac
}

wget_has_no_check() { wget --help 2>&1 | grep -q -- '--no-check-certificate'; }

download_url_to_file() {
    url="$1"
    out="$2"
    [ -n "$url" ] && [ -n "$out" ] || return 1
    rm -f "$out"

    if [ -x /bin/uclient-fetch ]; then
        /bin/uclient-fetch -O "$out" "$url" >/dev/null 2>&1 && [ -s "$out" ] && return 0
        rm -f "$out"
        /bin/uclient-fetch -O "$out" "$url" && [ -s "$out" ] && return 0
        rm -f "$out"
    fi

    if command -v uclient-fetch >/dev/null 2>&1; then
        uclient-fetch -O "$out" "$url" >/dev/null 2>&1 && [ -s "$out" ] && return 0
        rm -f "$out"
        uclient-fetch -O "$out" "$url" && [ -s "$out" ] && return 0
        rm -f "$out"
    fi

    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 15 --max-time 180 --retry 2 "$url" -o "$out" 2>/dev/null && [ -s "$out" ] && return 0
        rm -f "$out"
    fi

    if command -v wget >/dev/null 2>&1; then
        if wget_has_no_check; then
            wget -O "$out" "$url" && [ -s "$out" ] && return 0
        else
            wget -O "$out" "$url" && [ -s "$out" ] && return 0
        fi
        rm -f "$out"
    fi

    return 1
}

url_decode_sed() {
    printf '%s' "$1" | sed \
        -e 's/%2[Ff]/\//g' -e 's/%3[Aa]/:/g' -e 's/%40/@/g' \
        -e 's/%3[Dd]/=/g' -e 's/%26/\&/g' -e 's/%23/#/g' \
        -e 's/%2[Dd]/-/g' -e 's/%5[Ff]/_/g' -e 's/%2[Ee]/./g' \
        -e 's/%20/ /g'
}

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

parse_vless_url() {
    uri="$1"
    case "$uri" in vless://*) ;; *) return 1 ;; esac
    main="${uri#vless://}"; main="${main%%\?*}"; main="${main%%#*}"
    SING_UUID="${main%@*}"
    server_port="${main#*@}"
    SING_SERVER="${server_port%%:*}"
    SING_PORT="${server_port##*:}"
    query="${uri#*\?}"; [ "$query" = "$uri" ] && query=""; query="${query%%#*}"
    SING_FLOW=""; SING_FP="chrome"; SING_PBK=""; SING_SECURITY=""; SING_SID=""; SING_SNI=""; SING_SPX=""; SING_TYPE="tcp"
    OLD_IFS="$IFS"; IFS='&'
    for pair in $query; do
        key="${pair%%=*}"; val="${pair#*=}"; val="$(url_decode_sed "$val")"
        case "$key" in
            flow) SING_FLOW="$val" ;;
            fp) SING_FP="$val" ;;
            pbk) SING_PBK="$val" ;;
            security) SING_SECURITY="$val" ;;
            sid) SING_SID="$val" ;;
            sni) SING_SNI="$val" ;;
            spx) SING_SPX="$val" ;;
            type) SING_TYPE="$val" ;;
        esac
    done
    IFS="$OLD_IFS"
    [ -n "$SING_UUID" ] && [ -n "$SING_SERVER" ] && [ -n "$SING_PORT" ] || return 1
    case "$SING_PORT" in *[!0-9]*|'') return 1 ;; esac
    return 0
}

extract_vless_from_file() {
    f="$1"; [ -s "$f" ] || return 1
    tr ' \r\t' '\n' < "$f" 2>/dev/null | grep -ao 'vless://[^"<>[:space:]]*' | head -n 1 | sed 's/[",]$//' | grep -m1 '^vless://'
}

json_value() { txt="$1"; key="$2"; printf '%s' "$txt" | sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1; }
json_number() { txt="$1"; key="$2"; printf '%s' "$txt" | sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1; }

parse_json_profile() {
    f="$1"; [ -s "$f" ] || return 1
    one="$(tr -d '\n\r' < "$f" 2>/dev/null)"
    echo "$one" | grep -q '"type"[[:space:]]*:[[:space:]]*"vless"' || return 1
    obj="$(printf '%s' "$one" | sed 's/},{/}\n{/g' | grep '"type"[[:space:]]*:[[:space:]]*"vless"' | head -n 1)"
    [ -n "$obj" ] || obj="$one"
    SING_UUID="$(json_value "$obj" uuid)"
    SING_SERVER="$(json_value "$obj" server)"
    SING_PORT="$(json_number "$obj" server_port)"
    SING_FLOW="$(json_value "$obj" flow)"
    SING_SNI="$(json_value "$obj" server_name)"
    SING_FP="$(json_value "$obj" fingerprint)"; [ -n "$SING_FP" ] || SING_FP="chrome"
    SING_PBK="$(json_value "$obj" public_key)"
    SING_SID="$(json_value "$obj" short_id)"
    SING_SPX="$(json_value "$obj" spider_x)"
    SING_SECURITY="reality"; SING_TYPE="tcp"
    [ -n "$SING_UUID" ] && [ -n "$SING_SERVER" ] && [ -n "$SING_PORT" ] && [ -n "$SING_PBK" ] && [ -n "$SING_SNI" ] || return 1
    return 0
}

resolve_source() {
    src="$1"; tmp="/tmp/routewolf-singbox-source.txt"; dec="/tmp/routewolf-singbox-source.decoded"
    rm -f "$tmp" "$dec"
    case "$src" in
        vless://*) parse_vless_url "$src" && return 0; return 1 ;;
        http://*|https://*) download_url_to_file "$src" "$tmp" || return 1 ;;
        /*) [ -f "$src" ] && cp "$src" "$tmp" || return 1 ;;
        *) return 1 ;;
    esac
    link="$(extract_vless_from_file "$tmp" 2>/dev/null | head -n 1)"
    [ -n "$link" ] && parse_vless_url "$link" && { rm -f "$tmp" "$dec"; return 0; }
    parse_json_profile "$tmp" && { rm -f "$tmp" "$dec"; return 0; }
    if command -v base64 >/dev/null 2>&1; then base64 -d "$tmp" > "$dec" 2>/dev/null || base64 -D "$tmp" > "$dec" 2>/dev/null || true
    elif command -v openssl >/dev/null 2>&1; then openssl base64 -d -in "$tmp" -out "$dec" 2>/dev/null || true; fi
    if [ -s "$dec" ]; then
        link="$(extract_vless_from_file "$dec" 2>/dev/null | head -n 1)"
        [ -n "$link" ] && parse_vless_url "$link" && { rm -f "$tmp" "$dec"; return 0; }
        parse_json_profile "$dec" && { rm -f "$tmp" "$dec"; return 0; }
    fi
    rm -f "$tmp" "$dec"; return 1
}

write_config() {
    mkdir -p /etc/sing-box
    cfg="/etc/sing-box/config.json"
    uuid="$(json_escape "$SING_UUID")"; server="$(json_escape "$SING_SERVER")"; flow="$(json_escape "$SING_FLOW")"
    sni="$(json_escape "$SING_SNI")"; fp="$(json_escape "${SING_FP:-chrome}")"; pbk="$(json_escape "$SING_PBK")"
    sid="$(json_escape "$SING_SID")"; spx="$(json_escape "$SING_SPX")"
    cat > "$cfg" <<CFG
{
  "log": { "level": "warn" },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "interface_name": "sbtun0",
      "address": ["172.19.0.1/30"],
      "mtu": 1280,
      "auto_route": false,
      "strict_route": false,
      "stack": "system"
    }
  ],
  "outbounds": [
    {
      "type": "vless",
      "tag": "proxy",
      "server": "$server",
      "server_port": $SING_PORT,
      "uuid": "$uuid",
      "flow": "$flow",
      "tls": {
        "enabled": true,
        "server_name": "$sni",
        "utls": { "enabled": true, "fingerprint": "$fp" },
        "reality": { "enabled": true, "public_key": "$pbk", "short_id": "$sid" }
      },
      "transport": { "type": "tcp" }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "auto_detect_interface": true, "final": "proxy" }
}
CFG
    chmod 600 "$cfg" 2>/dev/null || true
}

if ! resolve_source "$SINGBOX_SOURCE_VALUE"; then
    echo "Failed to resolve Sing-box source: $(mask_secret "$SINGBOX_SOURCE_VALUE")"
    exit 1
fi
[ "$SING_SECURITY" = "reality" ] || { echo "Only VLESS Reality is supported"; exit 1; }
[ -n "$SING_PBK" ] && [ -n "$SING_SNI" ] || { echo "Reality public key/SNI missing"; exit 1; }

write_config
if command -v sing-box >/dev/null 2>&1; then
    sing-box check -c /etc/sing-box/config.json >/tmp/routewolf-singbox-check.log 2>&1 || { echo "sing-box config check failed: /tmp/routewolf-singbox-check.log"; exit 1; }
fi
/etc/init.d/sing-box enable >/dev/null 2>&1 || true
/etc/init.d/sing-box restart >/dev/null 2>&1 || /etc/init.d/sing-box start >/dev/null 2>&1 || { echo "sing-box failed to start"; exit 1; }

i=0
while [ "$i" -lt 20 ]; do ip link show sbtun0 >/dev/null 2>&1 && break; sleep 1; i=$((i+1)); done
if ip link show sbtun0 >/dev/null 2>&1; then
    mkdir -p /etc/routewolf
    echo "VPN_ROUTE_DEV='sbtun0'" > /etc/routewolf/route.conf
    /usr/sbin/routewolf-route.sh >/dev/null 2>&1 || true
    echo "Sing-box source updated: $(mask_secret "$SINGBOX_SOURCE_VALUE")"
    ip route show table vpn 2>/dev/null || true
else
    echo "sbtun0 was not created; RouteWolf remains fail-open"
    exit 1
fi
SBE
    chmod +x /usr/sbin/routewolf-singbox-update.sh

    cat << 'EOF' > /usr/sbin/rw
#!/bin/sh
# Short RouteWolf control command.
# Usage: rw help | status | diag | load | lists | repair | update | dco on|off|status | singbox ... | openvpn restart

CONF="/etc/routewolf/route.conf"
OVPN=""
DEFAULT_WG_MTU="${ROUTEWOLF_WG_MTU:-1280}"
DEFAULT_AWG_MTU="${ROUTEWOLF_AWG_MTU:-1280}"
DEFAULT_TUN_MTU="${ROUTEWOLF_TUN_MTU:-1280}"

valid_mtu() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 576 ] 2>/dev/null && [ "$1" -le 9000 ] 2>/dev/null
}

mtu_or_default() {
    _mtu="$1"; _default="$2"
    valid_mtu "$_default" || _default="1280"
    valid_mtu "$_mtu" && echo "$_mtu" || echo "$_default"
}

mtu_for_dev() {
    _dev="$1"
    case "$_dev" in
        wg*) echo "$(mtu_or_default "$(uci -q get network.$_dev.mtu 2>/dev/null)" "$DEFAULT_WG_MTU")" ;;
        awg*) echo "$(mtu_or_default "$(uci -q get network.$_dev.mtu 2>/dev/null)" "$DEFAULT_AWG_MTU")" ;;
        sbtun0|outline0) echo "$(mtu_or_default "" "$DEFAULT_TUN_MTU")" ;;
        *) echo "" ;;
    esac
}

apply_mtu_to_dev() {
    _dev="$1"; _mtu="$2"
    valid_mtu "$_mtu" || return 0
    case "$_dev" in
        wg*|awg*) uci set "network.$_dev.mtu=$_mtu" >/dev/null 2>&1 || true ;;
    esac
    ip link show dev "$_dev" >/dev/null 2>&1 && ip link set dev "$_dev" mtu "$_mtu" >/dev/null 2>&1 || true
}

rewrite_route_mtu() {
    _dev="$1"; _mtu="$2"; _gw="$3"
    mkdir -p /etc/routewolf
    {
        echo "VPN_ROUTE_DEV='$_dev'"
        [ -n "$_gw" ] && echo "VPN_ROUTE_GW='$_gw'"
        [ -n "$_mtu" ] && echo "VPN_ROUTE_MTU='$_mtu'"
    } > "$CONF"
}

mtu_status() {
    echo "=== configured WG/AWG MTU ==="
    for _dev in wg0 awg0 wg1 awg1; do
        _proto="$(uci -q get network.$_dev.proto 2>/dev/null)"
        [ -n "$_proto" ] || continue
        _mtu="$(uci -q get network.$_dev.mtu 2>/dev/null)"
        echo "$_dev proto=$_proto mtu=${_mtu:-unset}"
    done
    echo "=== active route MTU ==="
    [ -f "$CONF" ] && cat "$CONF" || true
    for _dev in wg0 awg0 sbtun0 outline0; do
        ip link show dev "$_dev" 2>/dev/null | awk -v d="$_dev" '/mtu/ {for(i=1;i<=NF;i++) if($i=="mtu") print d" runtime_mtu="$(i+1)}'
    done
}

mtu_set() {
    _mtu="$1"; [ -n "$_mtu" ] || _mtu="1280"
    valid_mtu "$_mtu" || { echo "Usage: rw mtu [576-9000]"; exit 1; }
    _changed=0
    for _dev in wg0 awg0 wg1 awg1; do
        _proto="$(uci -q get network.$_dev.proto 2>/dev/null)"
        case "$_proto" in wireguard|amneziawg) apply_mtu_to_dev "$_dev" "$_mtu"; echo "$_dev MTU=$_mtu"; _changed=1 ;; esac
    done
    [ "$_changed" = "1" ] && uci commit network >/dev/null 2>&1 || true
    [ -f "$CONF" ] && . "$CONF" 2>/dev/null || true
    if [ -n "${VPN_ROUTE_DEV:-}" ]; then
        rewrite_route_mtu "$VPN_ROUTE_DEV" "$_mtu" "${VPN_ROUTE_GW:-}"
        apply_mtu_to_dev "$VPN_ROUTE_DEV" "$_mtu"
    fi
    # apply_mtu_to_dev already updates each live VPN link. Restarting netifd
    # here also tears down PPPoE, LAN and Wi-Fi for an unrelated VPN change.
    repair_route
}

find_ovpn_config() {
    for sec in $(uci -q show openvpn 2>/dev/null | sed -n "s/^openvpn\.\([^.=]*\)\.enabled='1'.*/\1/p"); do
        cfg="$(uci -q get openvpn.$sec.config 2>/dev/null)"
        [ -n "$cfg" ] && [ -f "$cfg" ] && { echo "$cfg"; return 0; }
    done
    for f in /etc/openvpn/routewolf.ovpn /etc/openvpn/routing_openwrt.ovpn /etc/openvpn/VPN.ovpn /etc/openvpn/*.ovpn /etc/openvpn/*.conf; do
        [ -f "$f" ] && { echo "$f"; return 0; }
    done
    return 1
}

ovpn_gateway() {
    dev="${1:-tun0}"
    # Prefer kernel connected route (already normalized: 10.28.4.0/22 dev tun0 ...)
    ip -4 route show dev "$dev" scope link 2>/dev/null | awk 'NR==1 {split($1,n,"/"); split(n[1],o,"."); if (o[1]&&o[2]&&o[3]) {print o[1]"."o[2]"."o[3]"."(o[4]+1); exit}}' | grep -m1 . && return 0
    # Fallback from interface address/mask.
    ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4; exit}' | awk -F'[./]' '{a=$1;b=$2;c=$3;p=$5; if (p==22)c=int(c/4)*4; else if(p==23)c=int(c/2)*2; print a"."b"."c".1"}'
}

ensure_policy_rule_config() {
    grep -qE '^[[:space:]]*99[[:space:]]+vpn([[:space:]]|$)' /etc/iproute2/rt_tables 2>/dev/null || echo '99 vpn' >> /etc/iproute2/rt_tables
    # Remove legacy UCI rules. The init/hotplug helper owns persistence.
    while true; do
        idx="$(uci show network 2>/dev/null | sed -n "s/^network\.@rule\[\([0-9]*\)\]\.name='mark0x1'.*/\1/p" | head -n 1)"
        [ -n "$idx" ] || break
        uci -q delete "network.@rule[$idx]" || break
    done
    uci -q delete network.mark0x1
    uci -q delete network.routewolf_mark
    uci commit network >/dev/null 2>&1 || true
    return 0
}

repair_route() {
    ensure_policy_rule_config || { echo "Failed to prepare RouteWolf policy routing"; exit 1; }
    [ ! -f "$CONF" ] && [ -f /etc/domain-routing-route.conf ] && { mkdir -p /etc/routewolf; cp /etc/domain-routing-route.conf "$CONF" 2>/dev/null || true; }
    [ -f "$CONF" ] && . "$CONF"
    dev="${VPN_ROUTE_DEV:-}"
    [ -n "$dev" ] || for d in awg0 wg0 tun0 tun1 sbtun0 outline0; do ip link show "$d" >/dev/null 2>&1 && { dev="$d"; break; }; done
    [ -n "$dev" ] || { echo "No VPN device found"; exit 1; }
    mkdir -p /etc/routewolf
    mtu="$(mtu_for_dev "$dev")"
    gw=""
    case "$dev" in
        tun*) gw="$(ovpn_gateway "$dev" | head -n1)" ;;
    esac
    rewrite_route_mtu "$dev" "$mtu" "$gw"
    [ -n "$mtu" ] && apply_mtu_to_dev "$dev" "$mtu"
    /usr/sbin/routewolf-route.sh >/dev/null 2>&1 || true
    echo "=== route conf ==="
    cat "$CONF" 2>/dev/null
    echo "=== table vpn ==="
    ip route show table vpn 2>/dev/null
}

dns_redirect_delete() {
    while true; do
        id="$(uci show firewall 2>/dev/null | sed -n "s/^firewall\.@redirect\[\([0-9]*\)\]\.name='routewolf_force_dns'.*/\1/p" | head -n 1)"
        [ -n "$id" ] || break
        uci -q delete "firewall.@redirect[$id]" || break
    done
}

dns_force_status() {
    if uci show firewall 2>/dev/null | grep -q "name='routewolf_force_dns'"; then
        echo "RouteWolf LAN DNS interception: ON"
        uci show firewall 2>/dev/null | grep -A8 -B1 "name='routewolf_force_dns'" || true
    else
        echo "RouteWolf LAN DNS interception: OFF"
    fi
}

dns_force_on() {
    lan_ip="$(uci -q get network.lan.ipaddr 2>/dev/null)"
    [ -n "$lan_ip" ] || lan_ip="192.168.1.1"
    dns_redirect_delete
    sec="$(uci add firewall redirect)" || exit 1
    uci set "firewall.$sec.name=routewolf_force_dns" || exit 1
    uci set "firewall.$sec.src=lan" || exit 1
    uci add_list "firewall.$sec.proto=tcp" || exit 1
    uci add_list "firewall.$sec.proto=udp" || exit 1
    uci set "firewall.$sec.src_dport=53" || exit 1
    uci set "firewall.$sec.target=DNAT" || exit 1
    uci set "firewall.$sec.dest_ip=$lan_ip" || exit 1
    uci set "firewall.$sec.dest_port=53" || exit 1
    uci set "firewall.$sec.family=ipv4" || exit 1
    uci commit firewall || exit 1
    /etc/init.d/firewall restart >/dev/null 2>&1 || exit 1
    echo "RouteWolf LAN DNS interception enabled: LAN TCP/UDP 53 -> $lan_ip:53"
    echo "DoH/Private DNS is not intercepted and must be disabled on the client if it bypasses routing lists."
}

dns_force_off() {
    dns_redirect_delete
    uci commit firewall || exit 1
    /etc/init.d/firewall restart >/dev/null 2>&1 || exit 1
    echo "RouteWolf LAN DNS interception disabled"
}

dco_status() {
    cfg="$(find_ovpn_config)" || { echo "OpenVPN config not found"; exit 1; }
    echo "OpenVPN config: $cfg"

    if grep -qE '^[[:space:]]*disable-dco([[:space:]]|$)' "$cfg"; then
        cfg_off=1
    else
        cfg_off=0
    fi
    if dco_kmod_loaded; then
        mod_up=1
    else
        mod_up=0
    fi

    # Report the ACTUAL combined state, not two facts side by side that can
    # look contradictory. disable-dco in the config always wins: OpenVPN will
    # not use DCO no matter how ready the kernel module is.
    if [ "$cfg_off" = "1" ]; then
        echo "DCO: OFF - disable-dco is in the config, so OpenVPN will not use it"
        [ "$mod_up" = "1" ] && echo "  (kernel module is loaded and ready - just not used by this tunnel: rw dco on)"
    elif [ "$mod_up" = "1" ]; then
        echo "DCO: ON and verified - kernel module loaded, config allows it"
        echo "  Loaded does not guarantee it survives a rekey. If the tunnel drops its"
        echo "  IP after working fine for a while: dmesg | grep 'primary key slot'"
    else
        echo "DCO: requested in config but kernel module is NOT loaded right now"
        echo "  (this is the state that causes endless-reconnect on some builds; run: rw dco on)"
    fi

    if command -v opkg >/dev/null 2>&1; then
        opkg list-installed 2>/dev/null | grep -E '^kmod-ovpn-dco|^kmod-ovpn-dco-v2|^openvpn' || true
    elif command -v apk >/dev/null 2>&1; then
        apk list -I 2>/dev/null | grep -E 'ovpn-dco|openvpn' || true
    fi
}


# Returns 0 only if an ovpn-dco kernel module is ACTUALLY loaded right now
# (verified via lsmod), not just installed as a package. "Package installed
# but module not loaded" is exactly the state that produces endless-reconnect
# on some OpenWrt/X-WRT kernel builds (vermagic mismatch): OpenVPN keeps
# requesting DCO, the kernel side silently isn't there. Same verification
# pattern used for the AmneziaWG kmod.
dco_kmod_loaded() {
    lsmod 2>/dev/null | grep -qE '^ovpn_dco'
}

install_dco_if_possible() {
    if command -v opkg >/dev/null 2>&1; then
        if ! opkg list-installed 2>/dev/null | grep -qE '^kmod-ovpn-dco(-v2)? '; then
            opkg update >/dev/null 2>&1 || true
            opkg install kmod-ovpn-dco-v2 >/dev/null 2>&1 || opkg install kmod-ovpn-dco >/dev/null 2>&1 || true
        fi
    elif command -v apk >/dev/null 2>&1; then
        if ! apk list -I 2>/dev/null | grep -qE 'ovpn-dco'; then
            apk update >/dev/null 2>&1 || true
            apk add kmod-ovpn-dco-v2 >/dev/null 2>&1 || apk add kmod-ovpn-dco >/dev/null 2>&1 || true
        fi
    fi

    # A package being present is not proof it works. Verify by actually
    # loading it; only that counts as "DCO available" from here on.
    dco_kmod_loaded && return 0
    modprobe ovpn-dco-v2 >/dev/null 2>&1
    modprobe ovpn-dco >/dev/null 2>&1
    dco_kmod_loaded
}

dco_set() {
    mode="$1"
    cfg="$(find_ovpn_config)" || { echo "OpenVPN config not found"; exit 1; }
    cp "$cfg" "/root/$(basename "$cfg").backup.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    sed -i '/^[[:space:]]*disable-dco[[:space:]]*$/d' "$cfg"
    if [ "$mode" = "off" ]; then
        printf '\n# RouteWolf stability\ndisable-dco\n' >> "$cfg"
        echo "DCO disabled in $cfg"
    else
        if install_dco_if_possible; then
            echo "DCO enabled in $cfg (kernel module verified loaded)"
            echo "Known issue: some kmod-ovpn-dco-v2 builds can lose the tunnel's IPv4"
            echo "address hours into a session, with this in the kernel log:"
            echo "  dmesg | grep 'error while retrieving primary key slot'"
            echo "Module loading fine does not guarantee it survives a key rekey. If your"
            echo "tunnel becomes unreachable after working for a while, check dmesg for"
            echo "that line; if present, revert: rw dco off"
        else
            printf '\n# RouteWolf stability\ndisable-dco\n' >> "$cfg"
            echo "DCO kernel module could not be verified as loaded - staying on the"
            echo "stable non-DCO path (avoids endless-reconnect seen on some builds)."
            echo "The package may still be installing; check again: rw dco status"
        fi
    fi
    /etc/init.d/openvpn restart 2>/dev/null || true
    sleep 3
    repair_route
}


mask_secret() {
    case "$1" in
        vless://*) echo "vless://***" ;;
        http://*|https://*) printf '%s\n' "$1" | sed 's#\(https\{0,1\}://[^/]*/\).*#\1***#' ;;
        *) echo "***" ;;
    esac
}

quote_value() { printf "%s" "$1" | sed "s/'/'\\\\''/g"; }

singbox_save() {
    kind="$1"; value="$2"; auto="$3"; minutes="${4:-60}"
    [ -n "$value" ] || { echo "Empty Sing-box source"; exit 1; }
    case "$minutes" in *[!0-9]*|'') minutes=60 ;; esac
    [ "$minutes" -lt 15 ] 2>/dev/null && minutes=15
    mkdir -p /etc/routewolf
    qvalue="$(quote_value "$value")"
    cat > /etc/routewolf/singbox.conf <<SRC
SINGBOX_SOURCE_TYPE='$kind'
SINGBOX_SOURCE_VALUE='$qvalue'
SINGBOX_AUTO_UPDATE='$auto'
SINGBOX_UPDATE_MINUTES='$minutes'
SINGBOX_ROUTE_MODE='routewolf-safe'
SRC
    chmod 600 /etc/routewolf/singbox.conf 2>/dev/null || true
    if [ "$auto" = "1" ]; then
        sed -i '/routewolf-singbox-update/d' /etc/crontabs/root 2>/dev/null || true
        echo "*/$minutes * * * * /usr/sbin/routewolf-singbox-update.sh >/dev/null 2>&1" >> /etc/crontabs/root
        /etc/init.d/cron restart >/dev/null 2>&1 || true
    fi
    echo "Saved Sing-box source: $(mask_secret "$value")"
}

singbox_status() {
    echo "=== Sing-box source ==="
    if [ -f /etc/routewolf/singbox.conf ]; then
        . /etc/routewolf/singbox.conf 2>/dev/null || true
        echo "type: ${SINGBOX_SOURCE_TYPE:-unknown}"
        echo "auto_update: ${SINGBOX_AUTO_UPDATE:-0}, interval: ${SINGBOX_UPDATE_MINUTES:-60} min"
        echo "source: $(mask_secret "$SINGBOX_SOURCE_VALUE")"
    else
        echo "not configured"
    fi
    echo "=== service ==="
    /etc/init.d/sing-box status 2>/dev/null || { pidof sing-box >/dev/null 2>&1 && echo "running"; } || true
    command -v sing-box >/dev/null 2>&1 && sing-box version 2>/dev/null | head -n 2 || true
    echo "=== sbtun0 ==="; ip addr show sbtun0 2>/dev/null || echo "sbtun0 not found"
    echo "=== config check ==="; [ -f /etc/sing-box/config.json ] && sing-box check -c /etc/sing-box/config.json 2>/tmp/routewolf-singbox-check.log && echo OK || { echo "check failed or no config"; cat /tmp/routewolf-singbox-check.log 2>/dev/null; }
    echo "=== table vpn ==="; ip route show table vpn 2>/dev/null || true
}


cleanup_storage() {
    echo "=== RouteWolf safe cleanup ==="
    rm -rf /tmp/amneziawg /tmp/routewolf-awg-bin /tmp/routewolf-apk-bin         /tmp/routewolf-awg-customfeeds.list.* 2>/dev/null || true
    rm -f /tmp/amneziawg-install.sh /tmp/awg-openwrt-feed.pem         /tmp/awg-openwrt-packages.adb /tmp/routewolf-awg-install.log 2>/dev/null || true

    if command -v apk >/dev/null 2>&1; then
        if [ -f /etc/apk/world ] && grep -Eq '^nano([<>=~].*)?$' /etc/apk/world 2>/dev/null; then
            echo "Removing legacy nano request from APK world..."
            if ! apk del nano >/tmp/routewolf-cleanup.log 2>&1; then
                tmp="/tmp/routewolf-world.$$"
                grep -Ev '^nano([<>=~].*)?$' /etc/apk/world > "$tmp" 2>/dev/null || : > "$tmp"
                cat "$tmp" > /etc/apk/world && rm -f "$tmp"
            fi
        fi
        if [ -e /usr/bin/nano ] && ! apk info -e nano >/dev/null 2>&1; then
            rm -f /usr/bin/nano 2>/dev/null || true
        fi
        apk cache clean >/dev/null 2>&1 || true
    fi
    sync 2>/dev/null || true
    df -h /overlay /tmp 2>/dev/null || df -h / /tmp 2>/dev/null || true
}

case "$1" in
    help|-h|--help|"")
        cat <<'HELP'
rw commands:
  rw status          show short status
  rw diag            run diagnostics
  rw load            show router load/resources
  rw lists           refresh GitHub lists + apply valid entries
  rw lists report    show rejected entries and validation summary
  rw lists check [N] read-only DNS/ICMP checks (default 5, maximum 20 per kind)
  rw apply           apply current scripts/config/lists to router
  rw purge           clear stale runtime DNS/nft state and re-apply
  rw youtube [IP]    diagnose YouTube/Smart TV domain routing
  rw repair          repair policy route/table vpn
  rw mtu [1280]      show or set WG/AWG MTU, then repair route
  rw cleanup         clean interrupted RouteWolf/APK temporary files
  rw update          update project from GitHub and apply changes
  rw uninstall       remove RouteWolf after confirmation; keep VPN configs
  rw uninstall --help show removal options
  rw dco status      show OpenVPN DCO state
  rw dco off         disable OpenVPN DCO and restart OpenVPN
  rw dco on          enable/auto OpenVPN DCO and restart OpenVPN
  rw singbox status  show Sing-box status
  rw singbox set-link 'vless://...'
  rw singbox set-url  'https://.../sub-or-json'
  rw singbox update  refresh subscription/JSON and restart Sing-box
  rw singbox restart restart Sing-box and repair route
  rw outline status  show Outline status
  rw outline restart restart Outline client and repair route
  rw updates status|check|on|off|rollback  stable code updates
  rw health           check/repair domain nft sets
  rw watchdog status show universal tunnel watchdog status
  rw watchdog check  run tunnel test now
  rw watchdog restart restart the selected tunnel
  rw dns status      show LAN DNS interception state
  rw dns on          force ordinary LAN DNS through router dnsmasq
  rw dns off         remove RouteWolf LAN DNS interception
  rw openvpn restart restart OpenVPN and repair route
HELP
    ;;
    status)
        echo "=== RouteWolf status ==="
        [ -x /usr/sbin/routewolf-status.sh ] && /usr/sbin/routewolf-status.sh || true
        echo "=== table vpn ==="; ip route show table vpn 2>/dev/null || true
        echo "=== counters ==="; nft list ruleset 2>/dev/null | grep -E 'mark_domains|mark_subnet' -n || true
    ;;
    diag|diagnose) /usr/sbin/routewolf-diagnose.sh ;;
    load) /usr/sbin/routewolf-load.sh ;;
    lists|refresh)
        case "${2:-refresh}" in
            report)
                if [ -r /tmp/routewolf-list-validation.log ]; then cat /tmp/routewolf-list-validation.log
                else echo 'No report yet / Отчёта ещё нет: rw lists'; fi
            ;;
            check)
                limit=${3:-5}
                case "$limit" in ''|*[!0-9]*) echo 'Usage: rw lists check [1-20]'; exit 2;; esac
                [ "${#limit}" -le 2 ] && [ "$limit" -ge 1 ] && [ "$limit" -le 20 ] || { echo 'Usage: rw lists check [1-20]'; exit 2; }
                command -v timeout >/dev/null 2>&1 || { echo 'Bounded checks require timeout'; exit 1; }
                echo 'READ ONLY / БЕЗ ИЗМЕНЕНИЙ: DNS failure or no ICMP reply does not prove an invalid entry.'
                echo 'Ошибка DNS или отсутствие ICMP-ответа не доказывают некорректность адреса; записи не удаляются.'
                sed -n 's|^nftset=/\([^/]*\)/4#inet#fw4#vpn_domains$|\1|p' /tmp/dnsmasq.d/domains.lst 2>/dev/null | LC_ALL=C sort -u | head -n "$limit" | while IFS= read -r host; do
                    printf '%s\n' "$host" | grep -Eq '^[a-z0-9][a-z0-9.-]*[a-z0-9]$' || continue
                    if timeout 4 nslookup "$host" >/dev/null 2>&1; then echo "DNS_OK $host"; else echo "DNS_NO_ANSWER_OR_ERROR $host"; fi
                done
                awk -F/ '$2==32{print $1}' /tmp/lst/ipv4.lst 2>/dev/null | head -n "$limit" | while IFS= read -r address; do
                    printf '%s\n' "$address" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || continue
                    if timeout 3 ping -c 1 -W 2 "$address" >/dev/null 2>&1; then echo "ICMP_OK $address"; else echo "ICMP_NO_REPLY_OR_ERROR $address"; fi
                done
                echo 'CIDR is an address range; checking one host cannot establish reachability of the whole network.'
                echo 'CIDR — диапазон адресов; ответ одного узла не подтверждает доступность всей подсети.'
            ;;
            refresh) /usr/sbin/routewolf-apply.sh /tmp/routewolf-lists-apply.log ;;
            *) echo 'Usage: rw lists [report|check [1-20]]'; exit 2 ;;
        esac
    ;;
    health) /usr/sbin/routewolf-reliability.sh "${2:-check}" ;;
    updates) /usr/sbin/routewolf-stable-update.sh "${2:-status}" ;;
    apply) /usr/sbin/routewolf-apply.sh /tmp/routewolf-manual-apply.log ;;
    purge) /usr/sbin/routewolf-purge.sh ;;
    youtube|yt) /usr/sbin/routewolf-youtube.sh "$2" ;;
    tvfix|tv)
        dns_force_on
        uci set dhcp.@dnsmasq[0].filter_aaaa='1'
        uci commit dhcp
        /etc/init.d/firewall restart
        /etc/init.d/dnsmasq restart
        echo "TV fix applied: forced DNS is ON, AAAA/IPv6 DNS answers are filtered."
    ;;
    repair|route) repair_route ;;
    mtu)
        if [ -n "$2" ]; then mtu_set "$2"; else mtu_status; fi
    ;;
    cleanup) cleanup_storage ;;
    update)
        shift
        /usr/sbin/routewolf-update.sh "$@"
    ;;
    uninstall|remove)
        shift
        exec /usr/sbin/routewolf-uninstall.sh "$@"
    ;;
    dns)
        case "$2" in
            status|"") dns_force_status ;;
            on|enable) dns_force_on ;;
            off|disable) dns_force_off ;;
            *) echo "Usage: rw dns on|off|status"; exit 1 ;;
        esac
    ;;
    dco)
        case "$2" in
            status|"") dco_status ;;
            off|disable) dco_set off ;;
            on|enable) dco_set on ;;
            *) echo "Usage: rw dco on|off|status"; exit 1 ;;
        esac
    ;;
    awg)
        case "$2" in
            status|check|test|restart) /usr/sbin/routewolf-watchdog.sh "${2:-status}" ;;
            log|logs) logread | grep -Ei 'RouteWolf-watchdog|awg0|amneziawg|error|failed' | tail -n 120 ;;
            *) echo "Usage: rw awg status|check|restart|log"; exit 1 ;;
        esac
    ;;
    watchdog)
        case "$2" in
            status|check|test|restart|boot) /usr/sbin/routewolf-watchdog.sh "${2:-status}" ;;
            log|logs) logread | grep -Ei 'RouteWolf-watchdog|error|failed|recovered' | tail -n 120 ;;
            *) echo "Usage: rw watchdog status|check|restart|log"; exit 1 ;;
        esac
    ;;
    outline)
        case "$2" in
            status|"")
                echo "=== Outline / Shadowsocks ==="
                [ -f /etc/routewolf/outline.conf ] && echo "access key: configured (hidden)" || echo "not configured"
                /etc/init.d/sing-box status 2>/dev/null || true
                ip addr show outline0 2>/dev/null || echo "outline0 not found"
                echo "=== table vpn ==="; ip route show table vpn 2>/dev/null || true
            ;;
            restart) /usr/sbin/routewolf-watchdog.sh restart ;;
            log|logs) logread | grep -Ei 'sing-box|outline0|RouteWolf-watchdog|error|failed|panic' | tail -n 120 ;;
            *) echo "Usage: rw outline status|restart|log"; exit 1 ;;
        esac
    ;;
    singbox)
        case "$2" in
            status|"") singbox_status ;;
            set-link)
                src="$3"; [ -n "$src" ] || { printf "Paste vless:// link: "; read -r src; }
                singbox_save vless "$src" 0 60
                /usr/sbin/routewolf-singbox-update.sh
            ;;
            set-url|set-sub|subscription)
                src="$3"; [ -n "$src" ] || { printf "Paste subscription/JSON URL: "; read -r src; }
                min="$4"; [ -n "$min" ] || min=60
                singbox_save subscription "$src" 1 "$min"
                /usr/sbin/routewolf-singbox-update.sh
            ;;
            update|refresh) /usr/sbin/routewolf-singbox-update.sh ;;
            restart) /etc/init.d/sing-box restart; sleep 5; repair_route ;;
            log|logs) logread | grep -Ei 'sing-box|sbtun|routewolf-singbox|error|failed|panic' | tail -n 120 ;;
            test) ping -c 3 -I sbtun0 1.1.1.1 2>/dev/null || true; /usr/sbin/routewolf-singbox-update.sh ;;
            *) echo "Usage: rw singbox status|set-link|set-url|update|restart|log|test"; exit 1 ;;
        esac
    ;;
    openvpn)
        case "$2" in
            restart) /etc/init.d/openvpn restart; sleep 5; repair_route ;;
            *) echo "Usage: rw openvpn restart"; exit 1 ;;
        esac
    ;;
    *) echo "Unknown command: $1"; echo "Run: rw help"; exit 1 ;;
esac
EOF
    chmod +x /usr/sbin/rw


    # Backward-compatible wrappers from pre-RouteWolf builds.
    cat << 'EOF' > /usr/sbin/rwrt
#!/bin/sh
exec /usr/sbin/rw "$@"
EOF
    chmod +x /usr/sbin/rwrt
    cat << 'EOF' > /usr/sbin/row
#!/bin/sh
exec /usr/sbin/rw "$@"
EOF
    chmod +x /usr/sbin/row
    cat << 'EOF' > /usr/sbin/domain-routing-route.sh
#!/bin/sh
exec /usr/sbin/routewolf-route.sh "$@"
EOF
    chmod +x /usr/sbin/domain-routing-route.sh
    cat << 'EOF' > /usr/sbin/domain-routing-status.sh
#!/bin/sh
exec /usr/sbin/routewolf-status.sh "$@"
EOF
    chmod +x /usr/sbin/domain-routing-status.sh
    cat << 'EOF' > /usr/sbin/routing-openwrt-diagnose.sh
#!/bin/sh
exec /usr/sbin/routewolf-diagnose.sh "$@"
EOF
    chmod +x /usr/sbin/routing-openwrt-diagnose.sh
    cat << 'EOF' > /usr/sbin/routing-openwrt-load.sh
#!/bin/sh
exec /usr/sbin/routewolf-load.sh "$@"
EOF
    chmod +x /usr/sbin/routing-openwrt-load.sh
}



install_runtime_script() (
    source_file="${2:-$SCRIPT_DIR/runtime/$1}"
    destination="/usr/sbin/$1"
    sh -n "$source_file" || exit 1
    stage=$(mktemp "$destination.XXXXXX") || exit 1
    trap 'rm -f "$stage"' EXIT
    cp "$source_file" "$stage" && chmod 755 "$stage" && mv -f "$stage" "$destination"
)

install_stable_runtime() {
    for file in routewolf-fetch.sh routewolf-reliability.sh routewolf-stable-update.sh routewolf-update.sh; do
        [ -f "$SCRIPT_DIR/runtime/$file" ] || return 1
        sh -n "$SCRIPT_DIR/runtime/$file" || return 1
        cp "$SCRIPT_DIR/runtime/$file" "/usr/sbin/$file" || return 1
        chmod 755 "/usr/sbin/$file" || return 1
    done
    /usr/sbin/routewolf-reliability.sh repair || return 1
    # The bundled release is local and checksummed; no extra network installer.
    release_version=$(cat "$SCRIPT_DIR/version")
    release_manifest="$SCRIPT_DIR/releases/$release_version.manifest"
    [ -f "$release_manifest" ] || release_manifest="$SCRIPT_DIR/releases/stable.manifest"
    release_archive=$(sed -n 's/^archive=//p' "$release_manifest")
    case "$release_archive" in routewolf-v[0-9]*.tar.gz) ;; *) return 1 ;; esac
    case "$release_archive" in *[!a-zA-Z0-9.-]*) return 1 ;; esac
    # Lists were already applied by the provisioning step. Installing local
    # runtime files must also succeed when a repeated list download is offline.
    /usr/sbin/routewolf-stable-update.sh --provision-local "$SCRIPT_DIR/releases/$release_archive" "$release_manifest" || return 1
    install_runtime_script routewolf-watchdog.sh && install_runtime_script routewolf-healthcheck.sh &&
        install_runtime_script routewolf-youtube.sh "$SCRIPT_DIR/luci-app-routewolf/root/usr/libexec/routewolf-ui/youtube.sh"
}


add_routewolf() {
    clear_screen
    ui_header "$(prompt "RouteWolf list setup" "Настройка списков RouteWolf")"
    msgc "$C_GREEN" "List source: RouteWolf / Magnat" "Источник списков: RouteWolf / Магнат"
    msg "Domain and IP lists are used only for selective routing." "Списки доменов и IP используются только для выборочной маршрутизации."

    if [ "$1" = "update" ] || [ "$1" = "--update" ] || [ "${ROUTEWOLF_UPDATE_ONLY:-0}" = "1" ]; then
        choose_list_profile update
    else
        choose_list_profile install
    fi

    remove_firewall_section_by_name() {
        delete_uci_sections_by_name firewall "$1" "$2"
    }

    configure_ipv4_cidr_firewall() {
        set_ref=$(uci_sections_by_option firewall ipset name vpn_subnets | head -n 1)
        if [ -z "$set_ref" ]; then
            uci add firewall ipset >/dev/null
            uci set firewall.@ipset[-1].name='vpn_subnets'
            uci set firewall.@ipset[-1].match='dst_net'
            uci set firewall.@ipset[-1].loadfile='/tmp/lst/ipv4.lst'
        else
            uci set "$set_ref.match=dst_net"
            uci set "$set_ref.loadfile=/tmp/lst/ipv4.lst"
        fi

        rule_ref=$(uci_sections_by_option firewall rule name mark_subnet | head -n 1)
        [ -n "$rule_ref" ] || rule_ref=$(uci_sections_by_option firewall rule name mark_subnets | head -n 1)
        if [ -z "$rule_ref" ]; then
            uci add firewall rule >/dev/null
            uci set firewall.@rule[-1].name='mark_subnet'
            uci set firewall.@rule[-1].src='lan'
            uci set firewall.@rule[-1].dest='*'
            uci set firewall.@rule[-1].proto='all'
            uci set firewall.@rule[-1].ipset='vpn_subnets'
            uci set firewall.@rule[-1].set_mark='0x1'
            uci set firewall.@rule[-1].target='MARK'
            uci set firewall.@rule[-1].family='ipv4'
        else
            uci set "$rule_ref.src=lan"
            uci set "$rule_ref.dest=*"
            uci set "$rule_ref.proto=all"
            uci set "$rule_ref.ipset=vpn_subnets"
            uci set "$rule_ref.set_mark=0x1"
            uci set "$rule_ref.target=MARK"
            uci set "$rule_ref.family=ipv4"
        fi
        uci commit firewall
    }

    configure_ipv6_domain_firewall() {
        set_ref=$(uci_sections_by_option firewall ipset name vpn_domains6 | head -n 1)
        if [ -z "$set_ref" ]; then
            uci add firewall ipset >/dev/null
            uci set firewall.@ipset[-1].name='vpn_domains6'
            uci set firewall.@ipset[-1].match='dst_ip'
            uci set firewall.@ipset[-1].family='ipv6'
        else
            uci set "$set_ref.match=dst_ip"
            uci set "$set_ref.family=ipv6"
        fi

        rule_ref=$(uci_sections_by_option firewall rule name mark_domains6 | head -n 1)
        if [ -z "$rule_ref" ]; then
            uci add firewall rule >/dev/null
            uci set firewall.@rule[-1].name='mark_domains6'
            uci set firewall.@rule[-1].src='lan'
            uci set firewall.@rule[-1].dest='*'
            uci set firewall.@rule[-1].proto='all'
            uci set firewall.@rule[-1].ipset='vpn_domains6'
            uci set firewall.@rule[-1].set_mark='0x1'
            uci set firewall.@rule[-1].target='MARK'
            uci set firewall.@rule[-1].family='ipv6'
        else
            uci set "$rule_ref.src=lan"
            uci set "$rule_ref.dest=*"
            uci set "$rule_ref.proto=all"
            uci set "$rule_ref.ipset=vpn_domains6"
            uci set "$rule_ref.set_mark=0x1"
            uci set "$rule_ref.target=MARK"
            uci set "$rule_ref.family=ipv6"
        fi
        uci commit firewall
    }

    configure_ipv6_cidr_firewall() {
        set_ref=$(uci_sections_by_option firewall ipset name vpn_subnets6 | head -n 1)
        if [ -z "$set_ref" ]; then
            uci add firewall ipset >/dev/null
            uci set firewall.@ipset[-1].name='vpn_subnets6'
            uci set firewall.@ipset[-1].match='dst_net'
            uci set firewall.@ipset[-1].family='ipv6'
            uci set firewall.@ipset[-1].loadfile='/tmp/lst/ipv6.lst'
        else
            uci set "$set_ref.match=dst_net"
            uci set "$set_ref.family=ipv6"
            uci set "$set_ref.loadfile=/tmp/lst/ipv6.lst"
        fi

        rule_ref=$(uci_sections_by_option firewall rule name mark_subnet6 | head -n 1)
        if [ -z "$rule_ref" ]; then
            uci add firewall rule >/dev/null
            uci set firewall.@rule[-1].name='mark_subnet6'
            uci set firewall.@rule[-1].src='lan'
            uci set firewall.@rule[-1].dest='*'
            uci set firewall.@rule[-1].proto='all'
            uci set firewall.@rule[-1].ipset='vpn_subnets6'
            uci set firewall.@rule[-1].set_mark='0x1'
            uci set firewall.@rule[-1].target='MARK'
            uci set firewall.@rule[-1].family='ipv6'
        else
            uci set "$rule_ref.src=lan"
            uci set "$rule_ref.dest=*"
            uci set "$rule_ref.proto=all"
            uci set "$rule_ref.ipset=vpn_subnets6"
            uci set "$rule_ref.set_mark=0x1"
            uci set "$rule_ref.target=MARK"
            uci set "$rule_ref.family=ipv6"
        fi
        uci commit firewall
    }

    [ -n "$DOMAINS_URL" ] || echo "Warning: domain list URL is empty / URL списка доменов пустой"

    if [ -n "$IPV4_URL" ]; then
        configure_ipv4_cidr_firewall
    else
        remove_firewall_section_by_name ipset vpn_subnets
        remove_firewall_section_by_name rule mark_subnet
        uci commit firewall
    fi

    if [ "$IPV6_SUPPORT" = "1" ]; then
        uci -q delete dhcp.@dnsmasq[0].filter_aaaa
        uci commit dhcp
        configure_ipv6_domain_firewall
        if [ -n "$IPV6_URL" ]; then
            configure_ipv6_cidr_firewall
        else
            remove_firewall_section_by_name ipset vpn_subnets6
            remove_firewall_section_by_name rule mark_subnet6
            uci commit firewall
        fi
    else
        case "${ROUTEWOLF_SETUP_LUCI:-0}:${TUNNEL:-}:${SUB_MODE:-}" in
            1:*|*:singbox-subscription:full|*:singbox-subscription:json) ;;
            *)
                echo "IPv6 disabled: dnsmasq will filter AAAA answers / IPv6 отключён: dnsmasq будет фильтровать AAAA"
                uci set dhcp.@dnsmasq[0].filter_aaaa='1'
                uci commit dhcp
                ;;
        esac
        remove_firewall_section_by_name ipset vpn_domains6
        remove_firewall_section_by_name rule mark_domains6
        remove_firewall_section_by_name ipset vpn_subnets6
        remove_firewall_section_by_name rule mark_subnet6
        uci commit firewall
        IPV6_URL=""
    fi

    # Fresh installs also enable TV-safe DNS interception. Without this, many
    # Smart TV/Android TV devices may bypass dnsmasq and RouteWolf never sees
    # the domains that must fill vpn_domains.
    case "${ROUTEWOLF_SETUP_LUCI:-0}:${TUNNEL:-}:${SUB_MODE:-}" in
        1:*|*:singbox-subscription:full|*:singbox-subscription:json) ;;
        *) dns_force_on >/dev/null 2>&1 || true ;;
    esac

    mkdir -p /etc/routewolf
    {
        printf "LIST_PROFILE='%s'\n" "$(singbox_shell_quote "$LIST_PROFILE")"
        printf "DOMAINS_URL='%s'\n" "$(singbox_shell_quote "$DOMAINS_URL")"
        printf "IPV4_URL='%s'\n" "$(singbox_shell_quote "$IPV4_URL")"
        printf "IPV6_URL='%s'\n" "$(singbox_shell_quote "$IPV6_URL")"
        printf "IPV6_SUPPORT='%s'\n" "$(singbox_shell_quote "$IPV6_SUPPORT")"
    } > /etc/routewolf/user.conf
    chmod 600 /etc/routewolf/user.conf

    printf "\033[32;1mCreate script /etc/init.d/routewolf\033[0m\n"
cat << 'EOF' > /etc/init.d/routewolf
#!/bin/sh /etc/rc.common

START=99
CACHE_DIR="/etc/routewolf/lists"
TMP_DNSMASQ_DIR="/tmp/dnsmasq.d"
TMP_LIST_DIR="/tmp/lst"

load_config() {
    [ -f /etc/routewolf/user.conf ] && . /etc/routewolf/user.conf
    DOMAINS_URL=${DOMAINS_URL:-}
    IPV4_URL=${IPV4_URL:-}
    IPV6_URL=${IPV6_URL:-}
    IPV6_SUPPORT=${IPV6_SUPPORT:-0}
}

# Keep this downloader inside /etc/init.d/routewolf.
# The init script runs later under /etc/rc.common and cannot see functions
# from routewolf-install.sh. Older v31 generated routewolf without this
# function, which caused: download_url_to_file: not found.
wget_has_no_check() { wget --help 2>&1 | grep -q -- '--no-check-certificate'; }

download_url_to_file() {
    /usr/sbin/routewolf-fetch.sh "$1" "$2" 2097152
}

restore_cache() {
    cache="$1"; out="$2"; label="$3"
    # Cache may intentionally be empty when the GitHub list is empty.
    # /tmp is cleared on reboot, so restore even zero-byte cache files.
    if [ -e "$cache" ]; then
        cp "$cache" "$out"
        echo "Restored cached $label list"
    fi
}

download_file() {
    url="$1"; tmp="$2"; label="$3"
    [ -z "$url" ] && return 1
    echo "Downloading $label list"
    download_url_to_file "$url" "$tmp" || return 1
    ! grep -qiE '<html|<!doctype|404: *not found' "$tmp"
}

validate_domain_list() {
    file="$1"
    [ -f "$file" ] || return 1
    # Empty list is valid: it means "route nothing by domain".
    # This allows removing domains from GitHub and having them removed on the router.
    [ -s "$file" ] || return 0
    dnsmasq --conf-file="$file" --test 2>&1 | grep -q "syntax check OK"
}

normalize_domain_list() {
    raw="$1"; out="$2"
    report="${VALIDATION_REPORT:-/tmp/routewolf-list-validation.log}"
    if ! LC_ALL=C awk -v ipv6="$IPV6_SUPPORT" -v report="$report" '
        function note(reason,token) {
            rejected++
            gsub(/[^ -~]/,"?",token)
            if(samples++<50) printf "REJECT domains line=%d reason=%s value=%s\n",NR,reason,substr(token,1,160) >> report
        }
        function domain(d, original,parts,n,j,last) {
            original=d; d=tolower(d)
            sub(/^https?:\/\//,"",d); sub(/^\/\//,"",d)
            sub(/\/.*$/,"",d)
            # Strip an explicit numeric port, never arbitrary suffixes/userinfo.
            sub(/:[0-9]+$/,"",d)
            sub(/^\*\./,"",d); sub(/^\./,"",d); sub(/\.$/,"",d)
            if(length(d)>253 || d !~ /^[a-z0-9.-]+$/) {note("invalid-hostname",original);return}
            n=split(d,parts,".")
            if(n<2) {note("fully-qualified-name-required",original);return}
            for(j=1;j<=n;j++) {
                if(length(parts[j])<1 || length(parts[j])>63 || parts[j] !~ /^[a-z0-9]/ || parts[j] !~ /[a-z0-9]$/) {
                    note("invalid-label",original);return
                }
            }
            last=parts[n]
            if(last !~ /[a-z]/) {note("ip-or-numeric-tld-not-domain",original);return}
            if(seen[d]++) {duplicates++;return}
            accepted++
            print "nftset=/"d"/4#inet#fw4#vpn_domains"
            if(ipv6=="1") print "nftset=/"d"/6#inet#fw4#vpn_domains6"
        }
        {
            sub(/\r$/,"",$0)
            if($0 ~ /^[[:space:]]*(#|$)/) next
            sub(/[[:space:]]#.*$/,"",$0)
            if($0 ~ /[[:cntrl:]]/ && $0 !~ /\t/) {note("control-character",$0);next}
            gsub(/,/," ",$0)
            for(i=1;i<=NF;i++) {
                token=$i
                if(token ~ /^nftset=/) {
                    count=split(token,fields,"/")
                    target=fields[count]
                    if(count<3 || fields[1]!="nftset=" || (target!="4#inet#fw4#vpn_domains" && target!="6#inet#fw4#vpn_domains6")) {
                        note("foreign-or-unsafe-directive",token);fatal=1;continue
                    }
                    for(k=2;k<count;k++) domain(fields[k])
                } else if(token ~ /^[a-zA-Z_-]+=/) {
                    note("unsafe-dnsmasq-directive",token);fatal=1
                } else domain(token)
            }
        }
        END {
            printf "SUMMARY domains accepted=%d rejected=%d duplicates=%d fatal=%d\n",accepted,rejected,duplicates,fatal >> report
            exit fatal
        }
    ' "$raw" > "$out.unsorted"; then
        rm -f "$out.unsorted"; return 1
    fi
    LC_ALL=C sort -u "$out.unsorted" > "$out" || { rm -f "$out.unsorted"; return 1; }
    rm -f "$out.unsorted"
}

normalize_ipv4_cidr_list() {
    raw="$1"; out="$2"
    report="${VALIDATION_REPORT:-/tmp/routewolf-list-validation.log}"
    min_prefix="${ROUTEWOLF_IPV4_MIN_PREFIX:-16}"
    max_lines="${ROUTEWOLF_IPV4_MAX_LINES:-200000}"
    case "$min_prefix" in ''|*[!0-9]*) min_prefix=16;; esac
    [ "${#min_prefix}" -le 2 ] && [ "$min_prefix" -le 32 ] || min_prefix=16
    case "$max_lines" in ''|*[!0-9]*) max_lines=200000;; esac
    [ "${#max_lines}" -le 6 ] && [ "$max_lines" -ge 1 ] && [ "$max_lines" -le 200000 ] || max_lines=200000
    LC_ALL=C awk -v minp="$min_prefix" -v report="$report" '
        function note(reason,token) {
            rejected++;gsub(/[^ -~]/,"?",token)
            if(samples++<50) printf "REJECT ipv4 line=%d reason=%s value=%s\n",NR,reason,substr(token,1,160) >> report
        }
        function address(num,a,b,c,d) {
            a=int(num/16777216);num-=a*16777216;b=int(num/65536);num-=b*65536;c=int(num/256);d=num-c*256
            return sprintf("%d.%d.%d.%d",a,b,c,d)
        }
        {
            sub(/\r$/,"",$0)
            if($0 ~ /^[[:space:]]*(#|$)/) next
            sub(/[[:space:]]#.*$/,"",$0);gsub(/,/," ",$0)
            for(i=1;i<=NF;i++) {
                token=$i;n=split(token,p,"/")
                if(n>2 || (n==2 && p[2]!~/^(0|[1-9][0-9]?)$/)) {note("invalid-prefix",token);continue}
                ip=p[1];pref=(n==1?32:p[2]+0)
                if(split(ip,a,".")!=4) {note("invalid-ipv4",token);continue}
                valid=1;num=0
                for(j=1;j<=4;j++) {
                    if(a[j]!~/^[0-9]+$/ || length(a[j])>3 || (length(a[j])>1 && substr(a[j],1,1)=="0") || a[j]+0>255) valid=0
                    num=num*256+a[j]
                }
                if(!valid) {note("invalid-octet",token);continue}
                if(pref>32) {note("invalid-prefix",token);continue}
                if(pref<minp || pref==0) {note("network-too-wide",token);continue}
                size=2^(32-pref);base=int(num/size)*size
                if(base!=num) {note("host-bits-set_expected="address(base)"/"pref,token);continue}
                # Loopback, link-local, unspecified, multicast and reserved space
                # are unsuitable unicast VPN destinations. Private/CGN/documentation
                # networks remain valid: a user may intentionally route these.
                if(a[1]==0 || a[1]==127 || (a[1]==169&&a[2]==254) || a[1]>=224) {note("non-unicast-or-link-local",token);continue}
                accepted++
                printf "%.0f\t%.0f\t%s/%d\t%d\n",base,base+size-1,address(base),pref,NR
            }
        }
        END {printf "SUMMARY ipv4 syntax-accepted=%d rejected=%d\n",accepted,rejected >> report}
    ' "$raw" > "$out.records" || return 1
    LC_ALL=C sort -k1,1n -k2,2nr "$out.records" > "$out.sorted" || return 1
    awk -F '\t' -v report="$report" '
        {
            if(have && $2+0<=last) {
                redundant++
                if(samples++<50) printf "SKIP ipv4 line=%s reason=duplicate-or-covered-by-%s value=%s\n",$4,cover,$3 >> report
                next
            }
            have=1;last=$2+0;cover=$3;print $3;kept++
        }
        END {printf "SUMMARY ipv4 kept=%d duplicate-or-covered=%d\n",kept,redundant >> report}
    ' "$out.sorted" > "$out.tmp" || return 1
    lines=$(wc -l < "$out.tmp")
    rm -f "$out.records" "$out.sorted"
    if [ "$lines" -gt "$max_lines" ]; then
        printf 'FATAL ipv4 entries=%s limit=%s; previous lists retained\n' "$lines" "$max_lines" >> "$report"
        rm -f "$out.tmp"; return 1
    fi
    mv "$out.tmp" "$out"
}

normalize_ipv6_cidr_list() {
    raw="$1"; out="$2"
    report="${VALIDATION_REPORT:-/tmp/routewolf-list-validation.log}"
    LC_ALL=C awk -v report="$report" '
        function note(reason,token) {
            rejected++;gsub(/[^ -~]/,"?",token)
            if(samples++<50) printf "REJECT ipv6 line=%d reason=%s value=%s\n",NR,reason,substr(token,1,160) >> report
        }
        function hex(s, j,v) {v=0;for(j=1;j<=length(s);j++) v=v*16+index("0123456789abcdef",substr(s,j,1))-1;return v}
        function expand(s,parts,left,right,n,l,r,j,k,ip,bytes,pos,tail) {
            # IPv4-embedded IPv6 uses two final hextets.
            if(s ~ /\./) {
                pos=0;for(j=1;j<=length(s);j++) if(substr(s,j,1)==":") pos=j
                ip=substr(s,pos+1)
                if(split(ip,bytes,".")!=4) return 0
                for(j=1;j<=4;j++) if(bytes[j]!~/^[0-9]+$/ || length(bytes[j])>3 || bytes[j]+0>255 || (length(bytes[j])>1&&substr(bytes[j],1,1)=="0")) return 0
                tail=sprintf("%x:%x",bytes[1]*256+bytes[2],bytes[3]*256+bytes[4])
                s=substr(s,1,pos)tail
            }
            if(s!~/^[0-9a-f:]+$/) return 0
            n=split(s,parts,"::");if(n>2) return 0
            l=(parts[1]==""?0:split(parts[1],left,":"))
            r=(n==2&&parts[2]!=""?split(parts[2],right,":"):0)
            if((n==1&&l!=8)||(n==2&&l+r>=8)) return 0
            for(j=1;j<=l;j++) if(left[j]!~/^[0-9a-f]+$/||length(left[j])>4) return 0
            for(j=1;j<=r;j++) if(right[j]!~/^[0-9a-f]+$/||length(right[j])>4) return 0
            k=0
            for(j=1;j<=l;j++) words[++k]=hex(left[j])
            while(k<8-r) words[++k]=0
            for(j=1;j<=r;j++) words[++k]=hex(right[j])
            return 1
        }
        function compact(j,start,len,best,bestlen,s) {
            best=0;bestlen=0
            for(j=1;j<=8;j++) if(words[j]==0) {
                start=j;while(j<=8&&words[j]==0) j++;len=j-start
                if(len>bestlen&&len>=2) {best=start;bestlen=len}
                j--
            }
            s=""
            for(j=1;j<=8;j++) {
                if(j==best) {s=s"::";j+=bestlen-1;continue}
                if(s!=""&&substr(s,length(s),1)!=":") s=s":"
                s=s sprintf("%x",words[j])
            }
            return s
        }
        {
            sub(/\r$/,"",$0)
            if($0 ~ /^[[:space:]]*(#|$)/) next
            sub(/[[:space:]]#.*$/,"",$0);gsub(/,/," ",$0)
            for(i=1;i<=NF;i++) {
                token=tolower($i);n=split(token,p,"/")
                if(n>2 || (n==2 && p[2]!~/^(0|[1-9][0-9]?[0-9]?)$/)) {note("invalid-prefix",token);continue}
                pref=(n==1?128:p[2]+0)
                if(pref>128) {note("invalid-prefix",token);continue}
                if(!expand(p[1])) {note("invalid-ipv6",token);continue}
                if(pref<32) {note("network-too-wide-minimum-32",token);continue}
                if(words[1]>=65280 || (words[1]>=65152&&words[1]<=65215)) {note("multicast-or-link-local",token);continue}
                zero=1;for(j=1;j<=7;j++) if(words[j]!=0) zero=0
                if(zero && words[8]<=1) {note("unspecified-or-loopback",token);continue}
                remaining=pref;aligned=1;key=""
                for(j=1;j<=8;j++) {
                    bits=(remaining>16?16:remaining);size=2^(16-bits)
                    if(words[j]%size!=0) aligned=0
                    key=key sprintf("%04x",words[j]);remaining-=bits
                }
                if(!aligned) {note("host-bits-set",token);continue}
                accepted++;printf "%s\t%d\t%s/%d\t%d\n",key,pref,compact(),pref,NR
            }
        }
        END {printf "SUMMARY ipv6 syntax-accepted=%d rejected=%d\n",accepted,rejected >> report}
    ' "$raw" > "$out.records" || return 1
    LC_ALL=C sort -k1,1 -k2,2n "$out.records" > "$out.sorted" || return 1
    awk -F '\t' -v report="$report" '
        function digit(c) {return index("0123456789abcdef",c)-1}
        function covered(key,prefix,n,rem) {
            if(!have || prefix<lastprefix) return 0
            n=int(lastprefix/4);rem=lastprefix%4
            if(substr(key,1,n)!=substr(lastkey,1,n)) return 0
            return rem==0 || int(digit(substr(key,n+1,1))/2^(4-rem))==int(digit(substr(lastkey,n+1,1))/2^(4-rem))
        }
        {
            if(covered($1,$2+0)) {
                redundant++;if(samples++<50) printf "SKIP ipv6 line=%s reason=duplicate-or-covered-by-%s value=%s\n",$4,cover,$3 >> report
                next
            }
            have=1;lastkey=$1;lastprefix=$2+0;cover=$3;print $3;kept++
        }
        END {printf "SUMMARY ipv6 kept=%d duplicate-or-covered=%d\n",kept,redundant >> report}
    ' "$out.sorted" > "$out.tmp" || return 1
    rm -f "$out.records" "$out.sorted"
    lines=$(wc -l < "$out.tmp")
    if [ "$lines" -gt 200000 ]; then rm -f "$out.tmp"; printf 'FATAL ipv6 too many entries\n' >> "$report"; return 1; fi
    mv "$out.tmp" "$out"
}


publish_validation_report() {
    outcome=$1
    {
        printf 'RouteWolf list validation / Проверка списков: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'RESULT %s\n' "$outcome"
        echo 'REJECT = excluded / исключено; SKIP = duplicate or covered / дубль или вложенная подсеть'
        echo 'Validation checks syntax and routing safety, not domain ownership or internet reachability.'
        echo 'Проверяется корректность записи, а не принадлежность сервису или доступность в интернете.'
        [ ! -f "$VALIDATION_REPORT" ] || cat "$VALIDATION_REPORT"
    } | head -c 65536 > /tmp/routewolf-list-validation.log.new.$$
    mv /tmp/routewolf-list-validation.log.new.$$ /tmp/routewolf-list-validation.log
    [ ! -f "$VALIDATION_REPORT" ] || grep -E '^SUMMARY|^FATAL' "$VALIDATION_REPORT" || true
    echo 'Validation details / Подробности: rw lists report'
}

refresh_native () {
    load_config
    mkdir -p "$TMP_DNSMASQ_DIR" "$TMP_LIST_DIR" "$CACHE_DIR"

    # /tmp is cleared on reboot. Restore the last known good lists first,
    # then try to update from GitHub. If GitHub/DNS is unavailable at boot,
    # routing still works with the cached lists.
    restore_cache "$CACHE_DIR/domains.lst" "$TMP_DNSMASQ_DIR/domains.lst" domains
    restore_cache "$CACHE_DIR/ipv4.lst" "$TMP_LIST_DIR/ipv4.lst" ipv4
    restore_cache "$CACHE_DIR/ipv6.lst" "$TMP_LIST_DIR/ipv6.lst" ipv6

    if [ -n "$DOMAINS_URL" ]; then
        if download_file "$DOMAINS_URL" "$TMP_LIST_DIR/domains.raw" domains; then
            if normalize_domain_list "$TMP_LIST_DIR/domains.raw" "$TMP_LIST_DIR/domains.lst.new" && validate_domain_list "$TMP_LIST_DIR/domains.lst.new"; then
                if [ ! -s "$TMP_LIST_DIR/domains.lst.new" ] && grep -qE '^[[:space:]]*[^#[:space:]]' "$TMP_LIST_DIR/domains.raw"; then
                    echo "Invalid domain list: non-comment content produced no valid entries"
                    return 1
                fi
                mv "$TMP_LIST_DIR/domains.lst.new" "$TMP_DNSMASQ_DIR/domains.lst"
                cmp -s "$TMP_DNSMASQ_DIR/domains.lst" "$CACHE_DIR/domains.lst" || cp "$TMP_DNSMASQ_DIR/domains.lst" "$CACHE_DIR/domains.lst" || return 1
                echo "Domain list is ready: $(wc -l < "$TMP_DNSMASQ_DIR/domains.lst") entries"
            else
                echo "Warning: downloaded domain list is invalid after conversion"
                return 1
                rm -f "$TMP_LIST_DIR/domains.lst.new"
            fi
            rm -f "$TMP_LIST_DIR/domains.raw"
        else
            echo "Warning: failed to download domain list; retaining previous transaction"
            return 1
            rm -f "$TMP_LIST_DIR/domains.raw" "$TMP_LIST_DIR/domains.lst.new"
        fi
    fi

    if [ -f "$TMP_DNSMASQ_DIR/domains.lst" ]; then
        if ! validate_domain_list "$TMP_DNSMASQ_DIR/domains.lst"; then
            echo "Warning: cached domain list is invalid; removing temporary copy and keeping dnsmasq running without it"
            rm -f "$TMP_DNSMASQ_DIR/domains.lst"
        fi
    fi

    if [ -n "$IPV4_URL" ]; then
        if download_file "$IPV4_URL" "$TMP_LIST_DIR/ipv4.raw" ipv4; then
            if normalize_ipv4_cidr_list "$TMP_LIST_DIR/ipv4.raw" "$TMP_LIST_DIR/ipv4.lst.new"; then
                if [ ! -s "$TMP_LIST_DIR/ipv4.lst.new" ] && grep -qE '^[[:space:]]*[^#[:space:]]' "$TMP_LIST_DIR/ipv4.raw"; then
                    echo "Invalid ipv4 list: non-comment content produced no valid entries"
                    return 1
                fi
                mv "$TMP_LIST_DIR/ipv4.lst.new" "$TMP_LIST_DIR/ipv4.lst"
                cmp -s "$TMP_LIST_DIR/ipv4.lst" "$CACHE_DIR/ipv4.lst" || cp "$TMP_LIST_DIR/ipv4.lst" "$CACHE_DIR/ipv4.lst" || return 1
                echo "IPv4 CIDR list is ready: $(wc -l < "$TMP_LIST_DIR/ipv4.lst") entries"
            else
                echo "Warning: IPv4 list is invalid after conversion"
                return 1
                rm -f "$TMP_LIST_DIR/ipv4.lst.new"
            fi
            rm -f "$TMP_LIST_DIR/ipv4.raw"
        else
            echo "Warning: IPv4 list download failed; retaining previous transaction"
            return 1
            rm -f "$TMP_LIST_DIR/ipv4.raw" "$TMP_LIST_DIR/ipv4.lst.new"
        fi
        [ -e "$TMP_LIST_DIR/ipv4.lst" ] || : > "$TMP_LIST_DIR/ipv4.lst"
    fi

    if [ "$IPV6_SUPPORT" = "1" ] && [ -n "$IPV6_URL" ]; then
        if download_file "$IPV6_URL" "$TMP_LIST_DIR/ipv6.raw" ipv6; then
            if normalize_ipv6_cidr_list "$TMP_LIST_DIR/ipv6.raw" "$TMP_LIST_DIR/ipv6.lst.new"; then
                if [ ! -s "$TMP_LIST_DIR/ipv6.lst.new" ] && grep -qE '^[[:space:]]*[^#[:space:]]' "$TMP_LIST_DIR/ipv6.raw"; then
                    echo "Invalid ipv6 list: non-comment content produced no valid entries"
                    return 1
                fi
                mv "$TMP_LIST_DIR/ipv6.lst.new" "$TMP_LIST_DIR/ipv6.lst"
                cmp -s "$TMP_LIST_DIR/ipv6.lst" "$CACHE_DIR/ipv6.lst" || cp "$TMP_LIST_DIR/ipv6.lst" "$CACHE_DIR/ipv6.lst" || return 1
                echo "IPv6 CIDR list is ready: $(wc -l < "$TMP_LIST_DIR/ipv6.lst") entries"
            else
                echo "Warning: IPv6 list is invalid after conversion"
                return 1
                rm -f "$TMP_LIST_DIR/ipv6.lst.new"
            fi
            rm -f "$TMP_LIST_DIR/ipv6.raw"
        else
            echo "Warning: IPv6 list download failed; retaining previous transaction"
            return 1
            rm -f "$TMP_LIST_DIR/ipv6.raw" "$TMP_LIST_DIR/ipv6.lst.new"
        fi
        [ -e "$TMP_LIST_DIR/ipv6.lst" ] || : > "$TMP_LIST_DIR/ipv6.lst"
    fi

    [ -n "$DOMAINS_URL" ] || : > "$TMP_DNSMASQ_DIR/domains.lst"
    [ -n "$IPV4_URL" ] || : > "$TMP_LIST_DIR/ipv4.lst"
    [ "$IPV6_SUPPORT" = 1 ] && [ -n "$IPV6_URL" ] || : > "$TMP_LIST_DIR/ipv6.lst"
    return 0
}

# A list failure restores both persistent cache and runtime files. Code updates
# and lists are separate; unchanged lists never restart a healthy DNS/firewall.
start() (
    umask 077
    if [ -f /etc/routewolf/pending-runtime ] && [ -x /usr/sbin/routewolf-stable-update.sh ]; then
        owner=$(cat /tmp/routewolf-code-update.lock/pid 2>/dev/null || true)
        case "$owner" in ''|*[!0-9]*) owner=0 ;; esac
        if [ "$owner" = 0 ] || ! kill -0 "$owner" 2>/dev/null; then
            /usr/sbin/routewolf-stable-update.sh recover || return 1
            exec /etc/init.d/routewolf start
        fi
    fi
    updater=$(cat /tmp/routewolf-code-update.lock/pid 2>/dev/null || true)
    case "$updater" in ''|*[!0-9]*) ;; *) [ "$updater" = "$PPID" ] || { kill -0 "$updater" 2>/dev/null && return 75; } ;; esac
    lock=/tmp/routewolf-lists.lock
    work=/tmp/routewolf-lists.$$
    if ! mkdir "$lock" 2>/dev/null; then
        owner=$(cat "$lock/pid" 2>/dev/null || true)
        case "$owner" in ''|*[!0-9]*) return 75 ;; esac
        kill -0 "$owner" 2>/dev/null && return 75
        rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null || return 75
        mkdir "$lock" 2>/dev/null || return 75
    fi
    echo $$ >"$lock/pid"
    mkdir -p "$work" "$CACHE_DIR" "$TMP_DNSMASQ_DIR" "$TMP_LIST_DIR" || return 1
    VALIDATION_REPORT=$work/validation.log
    : > "$VALIDATION_REPORT"
    trap 'rm -rf "$work"; rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null || true' EXIT
    trap 'exit 1' HUP INT TERM
    # Restore cache before snapshotting, so boot without internet still has lists.
    boot_restore=0
    for spec in "domains.lst:$TMP_DNSMASQ_DIR/domains.lst" "ipv4.lst:$TMP_LIST_DIR/ipv4.lst" "ipv6.lst:$TMP_LIST_DIR/ipv6.lst"; do
        file=${spec%%:*}; target=${spec#*:}
        if [ ! -f "$target" ] && [ -f "$CACHE_DIR/$file" ]; then cp "$CACHE_DIR/$file" "$target" || return 1; boot_restore=1; fi
    done
    paths="$CACHE_DIR/domains.lst $CACHE_DIR/ipv4.lst $CACHE_DIR/ipv6.lst $TMP_DNSMASQ_DIR/domains.lst $TMP_LIST_DIR/ipv4.lst $TMP_LIST_DIR/ipv6.lst"
    for file in $paths; do
        if [ -e "$file" ]; then mkdir -p "$work/before$(dirname "$file")"; cp -p "$file" "$work/before$file" || return 1; fi
    done
    rollback_lists() {
        for file in $paths; do
            if [ -f "$work/before$file" ]; then cp -p "$work/before$file" "$file" || return 1; else rm -f "$file"; fi
        done
    }
    refresh_ok=1
    refresh_native || { rollback_lists || return 1; refresh_ok=0; }
    changed=$boot_restore
    for file in $paths; do
        if [ -f "$file" ] && ! cmp -s "$file" "$work/before$file"; then changed=1; fi
    done
    if [ "$changed" = 1 ]; then
        if ! fw4 check || ! fw4 reload || ! /etc/init.d/dnsmasq restart; then
            rollback_lists || return 1
            fw4 reload >/dev/null 2>&1 || true
            /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
            publish_validation_report 'APPLY_FAILED_PREVIOUS_LISTS_RESTORED'
            return 1
        fi
        /usr/sbin/routewolf-route.sh >/dev/null 2>&1 || true
    fi
    if [ "$refresh_ok" = 1 ]; then publish_validation_report 'VALID_ENTRIES_APPLIED'
    else publish_validation_report 'INPUT_FAILED_PREVIOUS_LISTS_RESTORED'; fi
    [ "$refresh_ok" = 1 ]
)

EOF

    chmod +x /etc/init.d/routewolf


    # Old init names remain as wrappers for compatibility.
    cat << 'EOF' > /etc/init.d/getdomains
#!/bin/sh /etc/rc.common
START=99
start() { /etc/init.d/routewolf start; }
restart() { /etc/init.d/routewolf restart; }
EOF
    chmod +x /etc/init.d/getdomains
    cat << 'EOF' > /etc/init.d/vpnroute
#!/bin/sh /etc/rc.common
START=98
start() { /etc/init.d/routewolf-route start; }
restart() { /etc/init.d/routewolf-route restart; }
EOF
    chmod +x /etc/init.d/vpnroute
    /etc/init.d/routewolf enable

    sed -i '/routewolf start/d;/routewolf-update.sh/d;/routewolf-apply.sh/d;/routewolf-healthcheck/d' /etc/crontabs/root 2>/dev/null || true
    # Nightly auto-update applies new project files from GitHub, regenerates RouteWolf scripts/config,
    # refreshes lists, restarts firewall/dnsmasq and repairs the policy route.
    echo "0 2 * * * /usr/sbin/routewolf-update.sh --lists-auto >/tmp/routewolf-lists-update.log 2>&1" >> /etc/crontabs/root
    echo "0 3 * * * /usr/sbin/routewolf-update.sh --code-auto >/tmp/routewolf-code-update.log 2>&1" >> /etc/crontabs/root
    echo "15 3 * * * /usr/sbin/routewolf-healthcheck.sh" >> /etc/crontabs/root
    if [ -f /etc/routewolf/singbox.conf ]; then
        . /etc/routewolf/singbox.conf 2>/dev/null || true
        if [ "${SINGBOX_AUTO_UPDATE:-0}" = "1" ]; then
            sed -i '/routewolf-singbox-update/d' /etc/crontabs/root 2>/dev/null || true
            mins="${SINGBOX_UPDATE_MINUTES:-60}"
            case "$mins" in *[!0-9]*|'') mins=60 ;; esac
            [ "$mins" -lt 15 ] 2>/dev/null && mins=15
            echo "*/$mins * * * * /usr/sbin/routewolf-singbox-update.sh >/dev/null 2>&1" >> /etc/crontabs/root
        fi
    fi
    /etc/init.d/cron enable
    /etc/init.d/cron restart

    if /etc/init.d/routewolf start >/tmp/routewolf-lists-refresh.log 2>&1; then
        if grep -qiE 'warning|failed|invalid|error' /tmp/routewolf-lists-refresh.log 2>/dev/null; then
            msgc "$C_YELLOW" "Lists were refreshed with warnings. Last output lines:" "Списки обновлены с предупреждениями. Последние строки вывода:"
            tail -n 20 /tmp/routewolf-lists-refresh.log 2>/dev/null || true
        else
            msgc "$C_GREEN" "RouteWolf lists were downloaded and prepared" "Списки RouteWolf загружены и подготовлены"
            [ -f /tmp/dnsmasq.d/domains.lst ] && msg "Domain entries: $(wc -l < /tmp/dnsmasq.d/domains.lst)" "Доменов в списке: $(wc -l < /tmp/dnsmasq.d/domains.lst)"
            [ -f /tmp/lst/ipv4.lst ] && msg "IPv4 CIDR entries: $(wc -l < /tmp/lst/ipv4.lst)" "IPv4 CIDR в списке: $(wc -l < /tmp/lst/ipv4.lst)"
        fi
    else
        msgc "$C_RED" "Failed to refresh RouteWolf lists. Last output lines:" "Не удалось обновить списки RouteWolf. Последние строки вывода:"
        tail -n 30 /tmp/routewolf-lists-refresh.log 2>/dev/null || true
        return 1
    fi
    return 0
}

add_internal_wg() {
    PROTOCOL_NAME=$1
    printf "\033[32;1mConfigure ${PROTOCOL_NAME}\033[0m\n"
    if [ "$PROTOCOL_NAME" = 'Wireguard' ]; then
        INTERFACE_NAME="wg1"
        CONFIG_NAME="wireguard_wg1"
        PROTO="wireguard"
        ZONE_NAME="wg_internal"

        if pkg_is_installed wireguard-tools; then
            msgc "$C_GREEN" "WireGuard is already installed" "WireGuard уже установлен"
        else
            msgc "$C_BLUE" "Installing WireGuard..." "Установка WireGuard..."
            pkg_install wireguard-tools
        fi
    fi

    if [ "$PROTOCOL_NAME" = 'AmneziaWG' ]; then
        INTERFACE_NAME="awg1"
        CONFIG_NAME="amneziawg_awg1"
        PROTO="amneziawg"
        ZONE_NAME="awg_internal"

        awg_choose_profile_mode
    fi

    ask_line "Enter the private key (from [Interface]):" "Введите PrivateKey (из [Interface]):" WG_PRIVATE_KEY_INT

    while true; do
        ask_line "Enter internal IP address with subnet, example 192.168.100.5/24 (from [Interface]):" "Введите внутренний IP-адрес с маской, пример 192.168.100.5/24 (из [Interface]):" WG_IP
        if echo "$WG_IP" | egrep -oq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]+$'; then
            break
        else
            echo "This IP is not valid. Please repeat"
        fi
    done

    ask_line "Enter the public key (from [Peer]):" "Введите PublicKey (из [Peer]):" WG_PUBLIC_KEY_INT
    ask_line "If use PresharedKey, Enter this (from [Peer]). If your don't use leave blank:" "Если используется PresharedKey, введите его; иначе оставьте пустым:" WG_PRESHARED_KEY_INT
    ask_line "Enter Endpoint host without port (Domain or IP) (from [Peer]):" "Введите Endpoint host без порта (домен или IP) (из [Peer]):" WG_ENDPOINT_INT

    ask_line "Enter Endpoint host port (from [Peer]) [51820]:" "Введите Endpoint port (из [Peer]) [51820]:" WG_ENDPOINT_PORT_INT
    WG_ENDPOINT_PORT_INT=${WG_ENDPOINT_PORT_INT:-51820}
    if [ "$WG_ENDPOINT_PORT_INT" = '51820' ]; then
        echo $WG_ENDPOINT_PORT_INT
    fi

    ask_line "Enter MTU [1280 recommended for Smart TV/YouTube]:" "Введите MTU [1280 рекомендуется для Smart TV/YouTube]:" INT_MTU

    if [ "$PROTOCOL_NAME" = 'AmneziaWG' ]; then
        ask_line "Enter Jc value (from [Interface]):" "Введите Jc (из [Interface]):" AWG_JC
        ask_line "Enter Jmin value (from [Interface]):" "Введите Jmin (из [Interface]):" AWG_JMIN
        ask_line "Enter Jmax value (from [Interface]):" "Введите Jmax (из [Interface]):" AWG_JMAX
        ask_line "Enter S1 value (from [Interface]):" "Введите S1 (из [Interface]):" AWG_S1
        ask_line "Enter S2 value (from [Interface]):" "Введите S2 (из [Interface]):" AWG_S2
        ask_line "Enter H1 value (from [Interface]):" "Введите H1 (из [Interface]):" AWG_H1
        ask_line "Enter H2 value (from [Interface]):" "Введите H2 (из [Interface]):" AWG_H2
        ask_line "Enter H3 value (from [Interface]):" "Введите H3 (из [Interface]):" AWG_H3
        ask_line "Enter H4 value (from [Interface]):" "Введите H4 (из [Interface]):" AWG_H4
        awg_ask_optional_config
        awg_resolve_profile_version || return 1
        install_awg_packages || return 1
    fi
    
    uci set network.${INTERFACE_NAME}=interface
    uci set network.${INTERFACE_NAME}.proto=$PROTO
    uci set network.${INTERFACE_NAME}.private_key=$WG_PRIVATE_KEY_INT
    uci set network.${INTERFACE_NAME}.listen_port='51821'
    uci set network.${INTERFACE_NAME}.addresses=$WG_IP
    if [ "$PROTOCOL_NAME" = "AmneziaWG" ]; then
        INT_MTU="$(routewolf_mtu_or_default "$INT_MTU" "$DEFAULT_AWG_MTU")"
    else
        INT_MTU="$(routewolf_mtu_or_default "$INT_MTU" "$DEFAULT_WG_MTU")"
    fi
    uci set network.${INTERFACE_NAME}.mtu="$INT_MTU"

    if [ "$PROTOCOL_NAME" = 'AmneziaWG' ]; then
        uci set network.${INTERFACE_NAME}.awg_jc=$AWG_JC
        uci set network.${INTERFACE_NAME}.awg_jmin=$AWG_JMIN
        uci set network.${INTERFACE_NAME}.awg_jmax=$AWG_JMAX
        uci set network.${INTERFACE_NAME}.awg_s1=$AWG_S1
        uci set network.${INTERFACE_NAME}.awg_s2=$AWG_S2
        uci set network.${INTERFACE_NAME}.awg_h1=$AWG_H1
        uci set network.${INTERFACE_NAME}.awg_h2=$AWG_H2
        uci set network.${INTERFACE_NAME}.awg_h3=$AWG_H3
        uci set network.${INTERFACE_NAME}.awg_h4=$AWG_H4
        awg_apply_optional_config "$INTERFACE_NAME" || return 1
    fi

    if ! uci show network | grep -q ${CONFIG_NAME}; then
        uci add network ${CONFIG_NAME}
    fi

    uci set network.@${CONFIG_NAME}[0]=$CONFIG_NAME
    uci set network.@${CONFIG_NAME}[0].name="${INTERFACE_NAME}_client"
    uci set network.@${CONFIG_NAME}[0].public_key=$WG_PUBLIC_KEY_INT
    uci set network.@${CONFIG_NAME}[0].preshared_key=$WG_PRESHARED_KEY_INT
    uci set network.@${CONFIG_NAME}[0].route_allowed_ips='0'
    uci set network.@${CONFIG_NAME}[0].persistent_keepalive='25'
    uci set network.@${CONFIG_NAME}[0].endpoint_host=$WG_ENDPOINT_INT
    uci set network.@${CONFIG_NAME}[0].allowed_ips='0.0.0.0/0'
    uci set network.@${CONFIG_NAME}[0].endpoint_port=$WG_ENDPOINT_PORT_INT
    uci commit network

    grep -q "110 vpninternal" /etc/iproute2/rt_tables || echo '110 vpninternal' >> /etc/iproute2/rt_tables

    # Deterministic named UCI rule; avoids anonymous @rule[-1] failures.
    delete_uci_sections_by_name network rule mark0x2
    uci -q delete network.mark0x2
    uci -q delete network.routewolf_internal_mark
    printf "\033[32;1mConfigure internal policy rule\033[0m\n"
    uci set network.routewolf_internal_mark='rule' || return 1
    uci set network.routewolf_internal_mark.mark='0x2/0x2' || return 1
    uci set network.routewolf_internal_mark.priority='110' || return 1
    uci set network.routewolf_internal_mark.lookup='110' || return 1
    uci commit network || return 1

    if ! uci show network | grep -q vpn_route_internal; then
        printf "\033[32;1mAdd route\033[0m\n"
        uci set network.vpn_route_internal=route
        uci set network.vpn_route_internal.name='vpninternal'
        uci set network.vpn_route_internal.interface=$INTERFACE_NAME
        uci set network.vpn_route_internal.table='vpninternal'
        uci set network.vpn_route_internal.target='0.0.0.0/0'
        uci commit network
    fi

    if ! uci show firewall | grep -q "@zone.*name='${ZONE_NAME}'"; then
        printf "\033[32;1mZone Create\033[0m\n"
        uci add firewall zone
        uci set firewall.@zone[-1].name=$ZONE_NAME
        uci set firewall.@zone[-1].network=$INTERFACE_NAME
        uci set firewall.@zone[-1].forward='REJECT'
        uci set firewall.@zone[-1].output='ACCEPT'
        uci set firewall.@zone[-1].input='REJECT'
        uci set firewall.@zone[-1].masq='1'
        uci set firewall.@zone[-1].mtu_fix='1'
        uci set firewall.@zone[-1].family='ipv4'
        uci commit firewall
    fi

    if ! uci show firewall | grep -q "@forwarding.*name='${ZONE_NAME}'"; then
        printf "\033[32;1mConfigured forwarding\033[0m\n"
        uci add firewall forwarding
        uci set firewall.@forwarding[-1]=forwarding
        uci set firewall.@forwarding[-1].name="${ZONE_NAME}-lan"
        uci set firewall.@forwarding[-1].dest=${ZONE_NAME}
        uci set firewall.@forwarding[-1].src='lan'
        uci set firewall.@forwarding[-1].family='ipv4'
        uci commit firewall
    fi

    if uci show firewall | grep -q "@ipset.*name='vpn_domains_internal'"; then
        printf "\033[32;1mSet already exist\033[0m\n"
    else
        printf "\033[32;1mCreate set\033[0m\n"
        uci add firewall ipset
        uci set firewall.@ipset[-1].name='vpn_domains_internal'
        uci set firewall.@ipset[-1].match='dst_net'
        uci commit firewall
    fi

    if uci show firewall | grep -q "@rule.*name='mark_domains_intenal'"; then
        printf "\033[32;1mRule for set already exist\033[0m\n"
    else
        printf "\033[32;1mCreate rule set\033[0m\n"
        uci add firewall rule
        uci set firewall.@rule[-1]=rule
        uci set firewall.@rule[-1].name='mark_domains_intenal'
        uci set firewall.@rule[-1].src='lan'
        uci set firewall.@rule[-1].dest='*'
        uci set firewall.@rule[-1].proto='all'
        uci set firewall.@rule[-1].ipset='vpn_domains_internal'
        uci set firewall.@rule[-1].set_mark='0x2'
        uci set firewall.@rule[-1].target='MARK'
        uci set firewall.@rule[-1].family='ipv4'
        uci commit firewall
    fi

    if uci show dhcp | grep -q "@ipset.*name='vpn_domains_internal'"; then
        printf "\033[32;1mDomain on vpn_domains_internal already exist\033[0m\n"
    else
        printf "\033[32;1mCreate domain for vpn_domains_internal\033[0m\n"
        uci add dhcp ipset
        uci add_list dhcp.@ipset[-1].name='vpn_domains_internal'
        uci add_list dhcp.@ipset[-1].domain='youtube.com'
        uci add_list dhcp.@ipset[-1].domain='googlevideo.com'
        uci add_list dhcp.@ipset[-1].domain='youtubekids.com'
        uci add_list dhcp.@ipset[-1].domain='googleapis.com'
        uci add_list dhcp.@ipset[-1].domain='ytimg.com'
        uci add_list dhcp.@ipset[-1].domain='ggpht.com'
        uci commit dhcp
    fi

    sed -i "/done/a sed -i '/youtube.com\\\|ytimg.com\\\|ggpht.com\\\|googlevideo.com\\\|googleapis.com\\\|youtubekids.com/d' /tmp/dnsmasq.d/domains.lst" "/etc/init.d/routewolf"

    service dnsmasq restart
    service network restart

    exit 0
}

awg_external_build_required() {
    # Standard release repositories use numeric x.y.z tags. Fork build IDs
    # cannot be mapped to another kernel by stripping their suffix.
    [ -z "${ROUTEWOLF_AWG_IPK_DIR:-}" ] || return 1
    [ -n "$1" ] || return 1
    if [ "$1" = SNAPSHOT ] &&
        { routewolf_rd03v2_standard || routewolf_rd03v2_repo >/dev/null; }; then return 1; fi
    if [ "$1" = 26.10_b202611201234 ] && routewolf_xwrt_build "$1"; then return 1; fi
    printf '%s\n' "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' && return 1
    return 0
}

install_awg_packages() {
    local rd03v2_repo
    AWG_FEED_ROOT="https://slava-shchipunov.github.io/awg-openwrt"
    AWG_LOG="/tmp/routewolf-awg-install.log"

    detect_pkg_manager || return 1
    if [ "$PKG_MANAGER" = apk ] && [ "${AWG_PROFILE_VERSION:-1.0}" = 3.1 ]; then
        AWG_FEED_ROOT="https://2grey.github.io/awg-openwrt"
        msg "Selecting the AWG 3.1 feed for this profile." \
            "Для этого конфига выбран репозиторий AWG 3.1."
    fi
    AWG_FEED_KEY_URL="${AWG_FEED_ROOT}/keys/awg-openwrt-feed.pem"

    awg_openwrt_version() {
        _v="$(ubus call system board 2>/dev/null | jsonfilter -e '@.release.version' 2>/dev/null)"
        [ -n "$_v" ] || _v="$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'.*/\1/p" /etc/openwrt_release 2>/dev/null)"
        _v="${_v%%-*}"
        printf '%s\n' "$_v"
    }

    awg_openwrt_target() {
        _t="$(ubus call system board 2>/dev/null | jsonfilter -e '@.release.target' 2>/dev/null)"
        [ -n "$_t" ] || _t="$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'.*/\1/p" /etc/openwrt_release 2>/dev/null)"
        printf '%s\n' "$_t"
    }

    awg_already_installed() {
        if command -v awg >/dev/null 2>&1 && \
           { [ -f /lib/netifd/proto/amneziawg.sh ] || [ -f /lib/netifd/proto/awg.sh ]; }; then
            return 0
        fi
        if pkg_is_installed amneziawg-tools && pkg_is_installed kmod-amneziawg && \
           { [ -f /lib/netifd/proto/amneziawg.sh ] || [ -f /lib/netifd/proto/awg.sh ] || pkg_is_installed luci-proto-amneziawg; }; then
            return 0
        fi
        return 1
    }

    awg_verify_install() {
        awg_ensure_legacy_command || return 1
        pkg_is_installed amneziawg-tools || return 1
        pkg_is_installed kmod-amneziawg || return 1
        [ -f /lib/netifd/proto/amneziawg.sh ] || \
        [ -f /lib/netifd/proto/awg.sh ] || \
        pkg_is_installed luci-proto-amneziawg || return 1
        return 0
    }

    awg_restore_apk_repo() {
        if [ "${AWG_REPO_EXISTED:-0}" = "1" ] && [ -f "${AWG_REPO_BACKUP:-}" ]; then
            cp "$AWG_REPO_BACKUP" "$AWG_REPO_FILE" 2>/dev/null || true
        elif [ "${AWG_REPO_EXISTED:-0}" = "0" ]; then
            rm -f "$AWG_REPO_FILE"
        fi
    }

    install_awg_with_apk_feed() {
        prepare_install_storage || return 1
        AWG_OWRT_VERSION="$(awg_openwrt_version)"
        AWG_OWRT_TARGET="$(awg_openwrt_target)"

        if [ -z "$AWG_OWRT_VERSION" ] || [ -z "$AWG_OWRT_TARGET" ]; then
            msgc "$C_RED" \
                "Cannot determine the exact OpenWrt version or target/subtarget." \
                "Не удалось определить точную версию OpenWrt или target/subtarget."
            return 1
        fi

        case "$AWG_OWRT_TARGET" in
            */*) ;;
            *)
                msgc "$C_RED" \
                    "Unexpected OpenWrt target: $AWG_OWRT_TARGET" \
                    "Некорректный target OpenWrt: $AWG_OWRT_TARGET"
                return 1
                ;;
        esac

        AWG_FEED_URL="${AWG_FEED_ROOT}/${AWG_OWRT_VERSION}/${AWG_OWRT_TARGET}/packages.adb"
        AWG_TMP_KEY="/tmp/awg-openwrt-feed.pem"
        AWG_TMP_INDEX="/tmp/awg-openwrt-packages.adb"
        rm -f "$AWG_TMP_KEY" "$AWG_TMP_INDEX"

        msgc "$C_BLUE" \
            "OpenWrt $AWG_OWRT_VERSION uses APK. Checking the official AmneziaWG APK feed..." \
            "OpenWrt $AWG_OWRT_VERSION использует APK. Проверка официального APK-репозитория AmneziaWG..."

        if ! download_url_to_file "$AWG_FEED_KEY_URL" "$AWG_TMP_KEY" || [ ! -s "$AWG_TMP_KEY" ]; then
            msgc "$C_RED" \
                "Failed to download the official AmneziaWG APK signing key." \
                "Не удалось скачать официальный ключ подписи APK AmneziaWG."
            return 1
        fi

        if ! download_url_to_file "$AWG_FEED_URL" "$AWG_TMP_INDEX" || [ ! -s "$AWG_TMP_INDEX" ]; then
            msgc "$C_RED" \
                "No official AmneziaWG APK feed was found for $AWG_OWRT_VERSION / $AWG_OWRT_TARGET." \
                "Официальный APK-репозиторий AmneziaWG для $AWG_OWRT_VERSION / $AWG_OWRT_TARGET не найден."
            msg "Feed checked: $AWG_FEED_URL" "Проверенный репозиторий: $AWG_FEED_URL"
            return 1
        fi

        mkdir -p /etc/apk/keys /etc/apk/repositories.d || return 1
        AWG_KEY_FILE=/etc/apk/keys/awg-openwrt-feed.pem
        [ "$AWG_FEED_ROOT" != https://2grey.github.io/awg-openwrt ] ||
            AWG_KEY_FILE=/etc/apk/keys/awg-2grey.pem
        cp "$AWG_TMP_KEY" "$AWG_KEY_FILE" || return 1
        chmod 644 "$AWG_KEY_FILE" 2>/dev/null || true

        AWG_REPO_FILE="/etc/apk/repositories.d/customfeeds.list"
        AWG_REPO_BACKUP="/tmp/routewolf-awg-customfeeds.list.backup.$$"
        AWG_REPO_EXISTED=0
        if [ -f "$AWG_REPO_FILE" ]; then
            AWG_REPO_EXISTED=1
            cp "$AWG_REPO_FILE" "$AWG_REPO_BACKUP" || return 1
        fi

        AWG_REPO_TMP="/tmp/routewolf-awg-customfeeds.list.$$"
        if [ -f "$AWG_REPO_FILE" ]; then
            grep -vE '(slava-shchipunov|2grey)\.github\.io/awg-openwrt/' "$AWG_REPO_FILE" > "$AWG_REPO_TMP" 2>/dev/null || true
        else
            : > "$AWG_REPO_TMP"
        fi
        printf '%s\n' "$AWG_FEED_URL" >> "$AWG_REPO_TMP"
        mv "$AWG_REPO_TMP" "$AWG_REPO_FILE" || return 1

        : > "$AWG_LOG"
        if ! apk_run update >>"$AWG_LOG" 2>&1; then
            awg_restore_apk_repo
            msgc "$C_RED" \
                "APK could not update the official AmneziaWG feed." \
                "APK не смог обновить официальный репозиторий AmneziaWG."
            tail -n 30 "$AWG_LOG" 2>/dev/null || true
            return 1
        fi

        # Install the required packages one by one. This keeps each transaction
        # small and avoids a large temporary extraction on 16 MB devices.
        # A stale nano entry from an older failed RouteWolf run is removed by
        # prepare_install_storage before the first APK transaction.
        for AWG_PKG in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do
            if [ "${AWG_UPGRADE_PACKAGES:-0}" != 1 ] && pkg_is_installed "$AWG_PKG"; then
                msgc "$C_GREEN" "$AWG_PKG is already installed" "$AWG_PKG уже установлен"
                continue
            fi

            AWG_FREE_KB="$(routewolf_free_kb)"
            [ -n "$AWG_FREE_KB" ] || AWG_FREE_KB=0
            if [ "$AWG_FREE_KB" -lt 1024 ] 2>/dev/null; then
                awg_restore_apk_repo
                msgc "$C_RED" \
                    "Less than 1 MB remains before installing $AWG_PKG. Installation stopped safely." \
                    "Перед установкой $AWG_PKG осталось меньше 1 МБ. Установка безопасно остановлена."
                return 1
            fi

            msgc "$C_BLUE" "Installing $AWG_PKG..." "Установка $AWG_PKG..."
            set -- "$AWG_PKG"
            [ "${AWG_UPGRADE_PACKAGES:-0}" != 1 ] || set -- --upgrade "$AWG_PKG"
            if ! apk_run add "$@" >>"$AWG_LOG" 2>&1; then
                awg_restore_apk_repo
                msgc "$C_RED" \
                    "Installation of $AWG_PKG failed." \
                    "Установка $AWG_PKG завершилась ошибкой."
                tail -n 30 "$AWG_LOG" 2>/dev/null || true
                msg \
                    "Choose the safe cleanup option on the next run if the error mentions no space or an old package such as nano." \
                    "При следующем запуске выберите безопасную очистку, если ошибка связана с нехваткой места или старым пакетом nano."
                return 1
            fi
            apk_run cache clean >/dev/null 2>&1 || true
        done

        # Translation is optional and is skipped on small flash. The RouteWolf
        # installer itself remains fully translated regardless of this package.
        AWG_TOTAL_KB="$(routewolf_total_kb)"
        AWG_FREE_KB="$(routewolf_free_kb)"
        [ -n "$AWG_TOTAL_KB" ] || AWG_TOTAL_KB=0
        [ -n "$AWG_FREE_KB" ] || AWG_FREE_KB=0
        if is_ru && [ "$AWG_TOTAL_KB" -gt 32768 ] 2>/dev/null && [ "$AWG_FREE_KB" -gt 4096 ] 2>/dev/null; then
            apk_run add luci-i18n-amneziawg-ru >>"$AWG_LOG" 2>&1 || true
            apk_run cache clean >/dev/null 2>&1 || true
        elif is_ru; then
            msgc "$C_YELLOW" \
                "The optional LuCI Russian translation was skipped to preserve flash space." \
                "Необязательный русский перевод LuCI пропущен для экономии flash-памяти."
        fi

        if ! awg_verify_install; then
            msgc "$C_RED" \
                "APK finished, but the AmneziaWG command/module/protocol was not detected." \
                "APK завершил работу, но команда, модуль или протокол AmneziaWG не обнаружены."
            tail -n 30 "$AWG_LOG" 2>/dev/null || true
            return 1
        fi

        mkdir -p /etc/routewolf
        printf '%s\n' "apk-feed $AWG_OWRT_VERSION $AWG_OWRT_TARGET" > /etc/routewolf/awg-package-source
        rm -f "$AWG_TMP_KEY" "$AWG_TMP_INDEX" "$AWG_REPO_BACKUP"
        return 0
    }

    awg_valid_ipk() {
        # A 200 response can still be an HTML error page or API JSON.
        # Official OpenWrt IPKs are gzip tar archives with these two members.
        _awg_members="$(tar -tzf - < "$1" 2>/dev/null)" || return 1
        printf '%s\n' "$_awg_members" | grep -Eq '^(\./)?control\.tar\.gz$' || return 1
        printf '%s\n' "$_awg_members" | grep -Eq '^(\./)?data\.tar\.gz$'
    }

    awg_download_ipk() {
        AWG_ASSET_NAME="${AWG_PKG}${AWG_POSTFIX}"
        AWG_IPK_URL="$AWG_RELEASE_URL/$AWG_ASSET_NAME"
        local snapshot snapshot_hash
        if snapshot=$(routewolf_snapshot_root) && snapshot_hash=$(routewolf_snapshot_awg_hash "$AWG_ASSET_NAME"); then
            printf 'RouteWolf snapshot: %s/awg/%s\n' "$snapshot" "$AWG_ASSET_NAME" >> "$AWG_LOG"
            if download_url_to_file "$snapshot/awg/$AWG_ASSET_NAME" "$AWG_IPK_FILE" >> "$AWG_LOG" 2>&1 &&
               [ "$(sha256sum "$AWG_IPK_FILE" | awk '{print $1}')" = "$snapshot_hash" ] &&
               awg_valid_ipk "$AWG_IPK_FILE"; then
                return 0
            fi
            rm -f "$AWG_IPK_FILE"
        fi
        if [ "$AWG_DIRECT_FAILED" != 1 ]; then
            printf 'Download: %s\n' "$AWG_IPK_URL" >> "$AWG_LOG"
            if download_url_to_file "$AWG_IPK_URL" "$AWG_IPK_FILE" >> "$AWG_LOG" 2>&1 && awg_valid_ipk "$AWG_IPK_FILE"; then
                return 0
            fi
            AWG_DIRECT_FAILED=1
        fi
        rm -f "$AWG_IPK_FILE"
        msg "Trying the official GitHub API for $AWG_ASSET_NAME..." \
            "Пробую официальный GitHub API для $AWG_ASSET_NAME..."
        # github.com can time out while api.github.com and the official asset
        # CDN remain reachable. Never use a third-party proxy or another release.
        if [ "$AWG_API_LOADED" != 1 ]; then
            AWG_API_LOADED=1
            AWG_API_INDEX="$AWG_IPK_WORK/release-v${AWG_OWRT_VERSION}.json"
            if ! download_url_to_file \
                "https://api.github.com/repos/Slava-Shchipunov/awg-openwrt/releases/tags/v${AWG_OWRT_VERSION}" \
                "$AWG_API_INDEX" >> "$AWG_LOG" 2>&1; then
                return 1
            fi
        fi
        command -v jsonfilter >/dev/null 2>&1 || return 1
        AWG_ASSET_ID="$(jsonfilter -i "$AWG_API_INDEX" -e "@.assets[@.name='$AWG_ASSET_NAME'].id" 2>/dev/null)"
        case "$AWG_ASSET_ID" in ''|*[!0-9]*)
            printf 'No exact IPK asset in the release API: %s\n' "$AWG_ASSET_NAME" >> "$AWG_LOG"
            return 1 ;;
        esac
        AWG_API_URL="https://api.github.com/repos/Slava-Shchipunov/awg-openwrt/releases/assets/$AWG_ASSET_ID?download=1"
        printf 'API download: %s\n' "$AWG_API_URL" >> "$AWG_LOG"
        # Older OpenWrt native clients cannot send the Accept header required
        # by GitHub's binary asset API. Install a capable client on demand.
        if ! command -v curl >/dev/null 2>&1 &&
            ! /bin/uclient-fetch --help 2>&1 | grep -q -- '--header' &&
            ! wget --help 2>&1 | grep -q -- '--header'; then
            pkg_install curl >> "$AWG_LOG" 2>&1 || return 1
        fi
        if ! download_url_to_file "$AWG_API_URL" "$AWG_IPK_FILE" 'Accept: application/octet-stream' >> "$AWG_LOG" 2>&1 ||
           ! awg_valid_ipk "$AWG_IPK_FILE"; then
            rm -f "$AWG_IPK_FILE"
            return 1
        fi
        AWG_ASSET_DIGEST="$(jsonfilter -i "$AWG_API_INDEX" -e "@.assets[@.name='$AWG_ASSET_NAME'].digest" 2>/dev/null)"
        if [ -n "$AWG_ASSET_DIGEST" ] && [ "$AWG_ASSET_DIGEST" != null ]; then
            AWG_ASSET_HASH="${AWG_ASSET_DIGEST#sha256:}"
            if [ "${#AWG_ASSET_HASH}" -ne 64 ] ||
               [ "$AWG_ASSET_DIGEST" = "$AWG_ASSET_HASH" ] ||
               ! command -v sha256sum >/dev/null 2>&1 ||
               [ "$(sha256sum "$AWG_IPK_FILE" | awk '{print $1}')" != "$AWG_ASSET_HASH" ]; then
                printf 'SHA-256 mismatch or unavailable for %s\n' "$AWG_ASSET_NAME" >> "$AWG_LOG"
                rm -f "$AWG_IPK_FILE"
                return 1
            fi
        fi
        return 0
    }

    install_awg_with_ipk_release() {
        AWG_OWRT_VERSION="$(awg_openwrt_version)"
        AWG_OWRT_TARGET="$(awg_openwrt_target)"
        # release.arch is absent in stock OpenWrt's system board response.
        AWG_PKGARCH="$(opkg print-architecture 2>/dev/null | awk '$3 > max {max=$3; arch=$2} END {print arch}')"
        if ! printf '%s\n' "$AWG_OWRT_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' ||
           ! printf '%s\n' "$AWG_OWRT_TARGET" | grep -Eq '^[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+$' ||
           ! printf '%s\n' "$AWG_PKGARCH" | grep -Eq '^[a-zA-Z0-9_-]+$'; then
            msgc "$C_RED" "Cannot identify the exact OpenWrt release, target or package architecture." \
                "Не удалось определить точную версию OpenWrt, target или архитектуру пакетов."
            return 1
        fi
        AWG_POSTFIX="_v${AWG_OWRT_VERSION}_${AWG_PKGARCH}_${AWG_OWRT_TARGET%/*}_${AWG_OWRT_TARGET#*/}.ipk"
        AWG_RELEASE_URL="https://github.com/Slava-Shchipunov/awg-openwrt/releases/download/v${AWG_OWRT_VERSION}"
        AWG_IPK_WORK="${ROUTEWOLF_AWG_IPK_DIR:-/tmp/routewolf-awg-ipk}"
        AWG_DIRECT_FAILED=0
        AWG_API_LOADED=0
        AWG_API_INDEX=""
        AWG_LUCI_PKG="luci-proto-amneziawg"
        case "$AWG_OWRT_VERSION" in
            23.05.[0-5]|24.10.[0-2]) AWG_LUCI_PKG="luci-app-amneziawg" ;;
        esac
        AWG_IPK_PACKAGES="kmod-amneziawg amneziawg-tools $AWG_LUCI_PKG"
        mkdir -p "$AWG_IPK_WORK" || return 1
        : > "$AWG_LOG"
        msgc "$C_BLUE" \
            "OpenWrt $AWG_OWRT_VERSION uses OPKG. AmneziaWG IPK: $AWG_PKGARCH / $AWG_OWRT_TARGET." \
            "OpenWrt $AWG_OWRT_VERSION использует OPKG. IPK AmneziaWG: $AWG_PKGARCH / $AWG_OWRT_TARGET."

        # Fetch all missing packages before installing any of them. Use the
        # shared downloader: a failed uclient-fetch can fall back to curl/wget.
        # A local directory is explicit: missing files never trigger a download.
        for AWG_PKG in $AWG_IPK_PACKAGES; do
            [ "${AWG_UPGRADE_PACKAGES:-0}" != 1 ] && pkg_is_installed "$AWG_PKG" && continue
            AWG_IPK_FILE="$AWG_IPK_WORK/${AWG_PKG}${AWG_POSTFIX}"
            if [ -n "${ROUTEWOLF_AWG_IPK_DIR:-}" ]; then
                if [ ! -s "$AWG_IPK_FILE" ] || ! awg_valid_ipk "$AWG_IPK_FILE"; then
                    msgc "$C_RED" "Local IPK file is missing or invalid: $AWG_IPK_FILE" \
                        "Нет локального IPK-файла или файл повреждён: $AWG_IPK_FILE"
                    return 1
                fi
            else
                AWG_IPK_URL="$AWG_RELEASE_URL/${AWG_PKG}${AWG_POSTFIX}"
                if ! awg_download_ipk; then
                    msgc "$C_RED" "Failed to download $AWG_PKG: $AWG_IPK_URL" \
                        "Не удалось скачать $AWG_PKG: $AWG_IPK_URL"
                    tail -n 30 "$AWG_LOG" 2>/dev/null || true
                    msg "Check GitHub connectivity, DNS, time/CA certificates and the exact release assets. Log: $AWG_LOG. You can transfer IPK files from a PC and set ROUTEWOLF_AWG_IPK_DIR." \
                        "Проверьте доступ к GitHub, DNS, время/CA-сертификаты и наличие файлов в точном релизе. Журнал: $AWG_LOG. Можно перенести IPK с ПК и указать ROUTEWOLF_AWG_IPK_DIR."
                    return 1
                fi
            fi
        done

        # Dependencies still come from the router's configured OpenWrt feeds.
        # OPKG must validate the kernel ABI and all dependencies; never force it.
        if ! pkg_update >> "$AWG_LOG" 2>&1; then
            if grep -Fq 'Signature check passed.' "$AWG_LOG"; then
                msgc "$C_YELLOW" "Some opkg feeds failed. Checking AmneziaWG dependencies against verified indexes." \
                    "Часть индексов opkg не скачалась. Проверяю зависимости AmneziaWG по проверенным индексам."
            else
                msgc "$C_RED" "Failed to update OpenWrt package indexes. Log: $AWG_LOG" \
                    "Не удалось обновить индексы пакетов OpenWrt. Журнал: $AWG_LOG"
                tail -n 30 "$AWG_LOG" 2>/dev/null || true
                return 1
            fi
        fi
        for AWG_PKG in $AWG_IPK_PACKAGES; do
            [ "${AWG_UPGRADE_PACKAGES:-0}" != 1 ] && pkg_is_installed "$AWG_PKG" && continue
            AWG_IPK_FILE="$AWG_IPK_WORK/${AWG_PKG}${AWG_POSTFIX}"
            if ! pkg_install "$AWG_IPK_FILE" >> "$AWG_LOG" 2>&1; then
                msgc "$C_RED" "OPKG could not install $AWG_PKG. Log: $AWG_LOG" \
                    "OPKG не смог установить $AWG_PKG. Журнал: $AWG_LOG"
                tail -n 30 "$AWG_LOG" 2>/dev/null || true
                return 1
            fi
            [ -n "${ROUTEWOLF_AWG_IPK_DIR:-}" ] || rm -f "$AWG_IPK_FILE"
        done
        if ! awg_verify_install; then
            msgc "$C_RED" "AmneziaWG command, packages or protocol are missing after installation." \
                "После установки не обнаружены команда, пакеты или протокол AmneziaWG."
            return 1
        fi
        [ -z "${AWG_API_INDEX:-}" ] || rm -f "$AWG_API_INDEX"
        mkdir -p /etc/routewolf
        printf '%s\n' "ipk-release $AWG_OWRT_VERSION $AWG_OWRT_TARGET" > /etc/routewolf/awg-package-source
        return 0
    }

    AWG_UPGRADE_PACKAGES=0
    awg_ensure_legacy_command || :
    if awg_already_installed; then
        AWG_VERSION="$(awg_installed_generation)"
        if [ "${FORCE_REINSTALL:-0}" != 1 ] && awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}"; then
            msgc "$C_GREEN" "Installed AmneziaWG packages support $AWG_VERSION; installation is skipped." \
                "Установленные пакеты AmneziaWG поддерживают $AWG_VERSION; установка пропускается."
            return 0
        fi
        AWG_UPGRADE_PACKAGES=1
    fi
    if routewolf_rd05_build; then
        routewolf_rd05_install awg || return 1
        AWG_VERSION=$(awg_installed_generation) || return 1
        awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}"
        return $?
    fi
    if routewolf_xwrt_build "$(awg_openwrt_version)"; then
        msg 'Selecting the verified Xiaomi R3 / X-Wrt 26.10 AmneziaWG 3.1 package.' \
            'Выбрана проверенная сборка AmneziaWG 3.1 для Xiaomi R3 / X-Wrt 26.10.'
        routewolf_xwrt_install_awg || return 1
        awg_verify_install || return 1
        AWG_VERSION=$(awg_installed_generation) || return 1
        awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}" || return 1
        return 0
    fi
    if [ "$PKG_MANAGER" = apk ] && routewolf_rd03v2_standard; then
        routewolf_rd03v2_standard install || return 1
        awg_verify_install || return 1
        AWG_VERSION=$(awg_installed_generation) || return 1
        awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}"
        return $?
    fi
    if [ "$PKG_MANAGER" = apk ] && rd03v2_repo=$(routewolf_rd03v2_repo); then
        msg 'Installing AmneziaWG from the signed ADCDS RD03v2 repository.' \
            'Устанавливаю AmneziaWG из подписанного репозитория ADCDS для RD03v2.'
        pkg_install --repositories-file /dev/null --repository "$rd03v2_repo" amneziawg-tools kmod-amneziawg || return 1
        awg_verify_install || return 1
        AWG_VERSION=$(awg_installed_generation) || return 1
        awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}" || return 1
        return 0
    fi
    if awg_external_build_required "$(awg_openwrt_version)"; then
        command -v reason >/dev/null 2>&1 && reason awg-custom-build || :
        msgc "$C_RED" "This firmware needs an AmneziaWG build for its exact kernel. No standard release URL applies." \
            "Для этой прошивки нужна сборка AmneziaWG под точное ядро. Стандартный каталог OpenWrt к ней не подходит."
        return 1
    fi
    if ! awg_can_install_profile "${AWG_PROFILE_VERSION:-1.0}" "${AWG_VERSION:-}" "$(awg_openwrt_version)"; then
        msgc "$C_RED" "The configured package sources have no build for this profile version." \
            "В подключённых источниках нет сборки для этой версии конфига. Используйте версию из подсказки совместимости."
        return 1
    fi
    msgc "$C_BLUE" "Installing AmneziaWG packages..." "Установка пакетов AmneziaWG..."

    case "$PKG_MANAGER" in
        apk)
            install_awg_with_apk_feed || return 1
            ;;
        opkg)
            install_awg_with_ipk_release || return 1
            ;;
        *)
            msgc "$C_RED" "Unsupported package manager: $PKG_MANAGER" "Неподдерживаемый пакетный менеджер: $PKG_MANAGER"
            return 1
            ;;
    esac

    AWG_VERSION="$(awg_installed_generation)"
    if ! awg_generation_supports "$AWG_VERSION" "${AWG_PROFILE_VERSION:-1.0}"; then
        msgc "$C_RED" "Installed AWG capabilities could not satisfy this profile. Configuration was not applied." \
            "Установленные пакеты AWG не подтверждают поддержку конфига. Настройки не применены."
        return 1
    fi
    msg "Installed AmneziaWG package capability: $AWG_VERSION" "Возможности установленных пакетов AmneziaWG: $AWG_VERSION"

}

install_luci_panel() {
    if [ ! -d /usr/share/luci/menu.d ] || [ ! -x /etc/init.d/rpcd ]; then
        check_repo || return 1
        pkg_install luci || return 1
    fi
    if dnsmasq --version 2>/dev/null | grep -q ' no-nftset'; then
        check_repo || return 1
        dnsmasqfull || return 1
    fi
    sh "$SCRIPT_DIR/runtime/routewolf-migrate.sh" || return 1
    if [ "$(uci -q get dhcp.@dnsmasq[0].confdir)" != /tmp/dnsmasq.d ]; then
        dnsmasqconfdir || return 1
        dnsmasq --test --conf-file=/dev/null --conf-dir=/tmp/dnsmasq.d || return 1
        /etc/init.d/dnsmasq restart || return 1
    fi
    sh "$SCRIPT_DIR/luci-app-routewolf/install.sh" || return 1
    install_project_entrypoints || return 1
    msg "Open LuCI → Services → RouteWolf." "Откройте LuCI → Службы → RouteWolf."
}

routewolf_save_channel() {
    local channel=$1 directory=${2:-/etc/routewolf} previous
    case "$channel" in main|testing) ;; *) return 2 ;; esac
    mkdir -p "$directory" || return 1
    if [ "$channel" = testing ]; then
        if [ ! -f "$directory/testing-previous-auto" ]; then
            previous=1
            grep -qx 'AUTO_CODE_UPDATES=0' "$directory/update.conf" 2>/dev/null && previous=0
            printf '%s\n' "$previous" > "$directory/testing-previous-auto" || return 1
        fi
        printf 'AUTO_CODE_UPDATES=0\n' > "$directory/update.conf" || return 1
    elif [ -f "$directory/testing-previous-auto" ]; then
        previous=$(cat "$directory/testing-previous-auto")
        case "$previous" in 0|1) ;; *) return 1 ;; esac
        printf 'AUTO_CODE_UPDATES=%s\n' "$previous" > "$directory/update.conf" || return 1
        rm -f "$directory/testing-previous-auto"
    fi
    printf '%s\n' "$channel" > "$directory/channel.new" &&
        mv "$directory/channel.new" "$directory/channel"
}

install_project_entrypoints() {
    local staged
    mkdir -p /usr/libexec/routewolf || return 1
    # rw update can be executing this file while its child installs the panel.
    # Rename a verified new inode instead of truncating the running shell input.
    staged=$(mktemp /usr/libexec/routewolf/project-update.sh.XXXXXX) || return 1
    if ! sh -n "$SCRIPT_DIR/update.sh" || ! cp "$SCRIPT_DIR/update.sh" "$staged" ||
       ! chmod 755 "$staged" || ! mv -f "$staged" /usr/libexec/routewolf/project-update.sh; then
        rm -f "$staged"
        return 1
    fi
    cp "$SCRIPT_DIR/project-entrypoint.sh" /usr/sbin/routewolf-update.sh &&
        cp "$SCRIPT_DIR/routewolf-uninstall.sh" /usr/sbin/routewolf-uninstall.sh &&
        cp "$SCRIPT_DIR/luci-app-routewolf/root/usr/libexec/routewolf-ui/components.sh" \
            "$SCRIPT_DIR/luci-app-routewolf/root/usr/libexec/routewolf-ui/dependencies.sh" /usr/libexec/routewolf/ &&
        chmod 755 /usr/libexec/routewolf/project-update.sh /usr/sbin/routewolf-update.sh /usr/sbin/routewolf-uninstall.sh || return 1
    routewolf_save_channel "${ROUTEWOLF_BRANCH:-$(cat /etc/routewolf/channel 2>/dev/null || echo main)}"
}

routewolf_runtime_files_present() {
    [ -x /etc/init.d/routewolf ] && [ -x /etc/init.d/routewolf-route ] &&
        [ -x /usr/sbin/rw ] && [ -x /usr/sbin/routewolf-route.sh ] &&
        [ -x /usr/sbin/routewolf-healthcheck.sh ]
}

install_luci_mode() {
    ROUTEWOLF_SETUP_LUCI=1
    INSTALL_STEP=0
    INSTALL_TOTAL_STEPS=1
    local complete_runtime=0 current pending=/etc/routewolf/luci-setup-pending
    current=$(cat /etc/routewolf/runtime_version 2>/dev/null || :)
    if [ -e "$pending" ] || [ "$current" != 60 ] || [ ! -s "$ROUTEWOLF_VERSION_FILE" ]; then
        complete_runtime=1
        INSTALL_TOTAL_STEPS=4
    fi
    if ! routewolf_runtime_files_present; then
        [ -z "$(uci changes network)" ] && [ -z "$(uci changes firewall)" ] && [ -z "$(uci changes dhcp)" ] || {
            msg "Save pending network, firewall and DNS changes first." "Сначала сохраните ожидающие изменения сети, firewall и DNS."
            return 1
        }
        TUNNEL=0
        complete_runtime=1
        INSTALL_TOTAL_STEPS=12
        run_step "$(prompt "Checking package repositories" "Проверка репозиториев пакетов")" check_repo || return 1
        run_step "$(prompt "Installing base packages" "Установка базовых пакетов")" add_packages || return 1
        run_step "$(prompt "Preparing DNS and DHCP" "Подготовка DNS и DHCP")" dnsmasqfull || return 1
        run_step "$(prompt "Configuring the routing rule" "Настройка правила маршрутизации")" add_mark || return 1
        run_step "$(prompt "Configuring domain routing" "Настройка маршрутизации по доменам")" add_set || return 1
        run_step "$(prompt "Configuring dnsmasq" "Настройка dnsmasq")" dnsmasqconfdir || return 1
        run_step "$(prompt "Installing RouteWolf commands" "Установка команд RouteWolf")" install_management_commands || return 1
        run_step "$(prompt "Preparing lists" "Подготовка списков")" add_routewolf update || return 1
    fi
    if [ "$complete_runtime" = 1 ]; then
        mkdir -p /etc/routewolf && touch "$pending" || return 1
        run_step "$(prompt "Installing the stable runtime" "Установка стабильного ядра RouteWolf")" install_stable_runtime || return 1
        run_step "$(prompt "Checking routing" "Проверка маршрутизации")" validate_routewolf_installation || return 1
        write_installed_version || return 1
    fi
    run_step "$(prompt "Installing the LuCI panel" "Установка панели LuCI")" install_luci_panel || return 1
    if [ "$complete_runtime" = 1 ]; then
        if routewolf_rd05_build; then
            # Initial LuCI setup leaves WAN in place. LuCI brings up the VPN when a profile is selected.
            run_step "$(prompt "Checking routing and DNS" "Проверка маршрутизации и DNS")" validate_routewolf_installation || return 1
        else
            run_step "$(prompt "Restarting network" "Перезапуск сети")" /etc/init.d/network restart || return 1
            validate_routewolf_installation || return 1
        fi
        rm -f "$pending" || return 1
    fi
}

doh_question() {
    want_doh=no
    [ -t 0 ] || return 0
    [ ! -e /etc/config/https-dns-proxy ] && [ ! -e /etc/init.d/https-dns-proxy ] || {
        msg "Existing DoH configuration preserved." "Существующие настройки DoH сохранены."
        return 0
    }
    printf '%s' 'Установить Google DNS over HTTPS (DoH) для доменов списка без DNS профиля? / Install Google DoH for listed domains without profile DNS? [y/N]: '
    read -r choice || choice=
    case "$choice" in y|Y|yes|YES|Yes|д|Д|да|Да|ДА) want_doh=yes ;; esac
}

install_google_doh() (
    local cfg=/etc/config/https-dns-proxy proxy=/etc/init.d/https-dns-proxy
    local helper=/etc/routewolf/doh.sh service=/etc/init.d/routewolf-doh
    [ -f "$SCRIPT_DIR/runtime/routewolf-doh.sh" ] || return 1
    [ ! -e "$cfg" ] && [ ! -e "$proxy" ] && [ ! -e "$service" ] || return 1
    [ -z "$(uci -q changes dhcp)" ] && [ -z "$(uci -q changes https-dns-proxy)" ] || return 1
    [ "$(uci -q get 'dhcp.@dnsmasq[0].confdir')" = /tmp/dnsmasq.d ] || return 1
    command -v timeout >/dev/null && command -v nslookup >/dev/null || return 1
    if grep -qi ':13BE ' /proc/net/udp /proc/net/udp6 2>/dev/null; then return 1; fi
    # Stage non-intercepting settings BEFORE OpenWrt starts package services.
    (set -C; umask 077; cat >"$cfg" <<'RW_DOH_CONFIG'
config main 'config'
    option dnsmasq_config_update '-'
    option force_dns '0'
    option notrack_dns '0'
    option canary_domains_icloud '0'
    option canary_domains_mozilla '0'

config https-dns-proxy 'routewolf_google'
    option listen_addr '127.0.0.1'
    option listen_port '5054'
    option bootstrap_dns '8.8.8.8,8.8.4.4'
    option resolver_url 'https://dns.google/dns-query'
RW_DOH_CONFIG
    ) || return 1
    if ! pkg_install ca-bundle https-dns-proxy; then
        [ -e "$proxy" ] || rm -f "$cfg"
        return 1
    fi
    [ "$(uci -q get https-dns-proxy.config.force_dns)" = 0 ] &&
        [ "$(uci -q get https-dns-proxy.config.dnsmasq_config_update)" = - ] &&
        [ "$(uci -q get https-dns-proxy.routewolf_google.resolver_url)" = https://dns.google/dns-query ] ||
        { "$proxy" stop; "$proxy" disable; return 1; }
    "$proxy" enable && "$proxy" restart || return 1
    if [ -d /www/luci-static ] || pkg_is_installed luci-base; then
        if pkg_install luci-app-https-dns-proxy; then
            if pkg_is_installed luci-i18n-base-ru || [ "$(uci -q get luci.main.lang)" = ru ]; then
                pkg_install luci-i18n-https-dns-proxy-ru ||
                    echo 'RouteWolf: русский перевод DoH недоступен / Russian translation unavailable.'
            fi
        else
            echo 'RouteWolf: панель DoH недоступна / DoH UI unavailable.'
        fi
    fi
    cp "$SCRIPT_DIR/runtime/routewolf-doh.sh" "$helper" && chmod 755 "$helper" || return 1
    cat > "$service" <<'RW_DOH_SERVICE'
#!/bin/sh /etc/rc.common
START=98
STOP=07
USE_PROCD=1
start_service() {
    /etc/routewolf/doh.sh prepare || return 1
    procd_open_instance
    procd_set_param command /etc/routewolf/doh.sh monitor
    procd_set_param respawn 3600 5 0
    procd_close_instance
}
stop_service() { /etc/routewolf/doh.sh stop; }
RW_DOH_SERVICE
    chmod 755 "$service" && "$service" enable && "$service" start || return 1
    if "$helper" probe; then
        echo 'RouteWolf: Google DoH OK (127.0.0.1:5054).'
    else
        echo 'RouteWolf: Google DoH не отвечает, повтор через 30 с / unavailable, retrying in 30s.'
    fi
)

finish_doh() {
    [ "$want_doh" = yes ] || return 0
    install_google_doh || echo 'RouteWolf: настройка DoH не завершена / DoH setup incomplete.' >&2
}

# Choose installer language before any interactive menu.
if [ "${1:-}" = --update ]; then
    shift
    exec sh "$SCRIPT_DIR/update.sh" "$@"
fi
if [ "${ROUTEWOLF_UPDATE_ONLY:-0}" = 1 ]; then
    exec sh "$SCRIPT_DIR/update.sh" "$@"
fi
if [ "${1:-}" = --luci-panel ]; then
    if ! routewolf_runtime_files_present; then
        msg "RouteWolf runtime files are missing. Run install.sh and choose LuCI setup to repair them." \
            "Не хватает файлов RouteWolf. Запустите install.sh и выберите установку для LuCI."
        exit 1
    fi
    install_luci_panel
    exit "$?"
fi
if [ "${1:-}" = --console ] || [ "${1:-}" = --reinstall ]; then
    choose_language
fi

doh_question
# System Details
MODEL=$(cat /tmp/sysinfo/model 2>/dev/null)
. /etc/os-release
ui_header "$(prompt "RouteWolf installer" "Установка RouteWolf")"
printf "%b%s%b\n" "$C_BLUE" "$(prompt "Model: $MODEL" "Модель: $MODEL")" "$C_RESET"
printf "%b%s%b\n" "$C_BLUE" "$(prompt "OpenWrt: $OPENWRT_RELEASE" "OpenWrt: $OPENWRT_RELEASE")" "$C_RESET"
validate_routewolf_installation() {
    # Final deterministic checks. Do not print a green completion banner when
    # the persistent rule or its runtime instance is missing.
    sleep 2
    [ -x /usr/sbin/routewolf-route.sh ] || {
        msgc "$C_RED" "Route helper is missing" "Отсутствует скрипт восстановления маршрута"
        return 1
    }
    /etc/init.d/routewolf-route enable || return 1
    /usr/sbin/routewolf-route.sh >/tmp/routewolf-final-route.log 2>&1 || {
        msgc "$C_RED" "Route helper failed" "Скрипт восстановления маршрута завершился ошибкой"
        tail -n 20 /tmp/routewolf-final-route.log 2>/dev/null || true
        return 1
    }

    local check_fwmark=1
    if [ "${ROUTEWOLF_SETUP_LUCI:-0}" = 1 ] && routewolf_rd05_build && [ ! -s /etc/routewolf/route.conf ]; then
        check_fwmark=0
    fi
    if [ "$check_fwmark" = 1 ] && ! ip rule show 2>/dev/null | grep -Eq '^100:.*fwmark 0x1(/0x1)?.*lookup (vpn|99)'; then
        msgc "$C_RED" "Runtime fwmark rule is missing" "В работающей системе отсутствует правило fwmark"
        ip rule show 2>/dev/null || true
        return 1
    fi

    if [ "${ROUTEWOLF_SETUP_LUCI:-0}" != 1 ] &&
        /usr/sbin/routewolf-watchdog.sh managed-default; then
        msgc "$C_RED" "Unsafe VPN default route found in main table" "В основной таблице найден опасный маршрут по умолчанию через VPN"
        ip route show default 2>/dev/null || true
        return 1
    fi

    ready=0
    for attempt in $(seq 1 30); do
        if /usr/sbin/routewolf-watchdog.sh uplink-ready; then ready=1; break; fi
        sleep 1
    done
    if [ "$ready" != 1 ]; then
        msgc "$C_RED" "No usable IPv4 or IPv6 default route; check the internet interface in OpenWrt." "Нет рабочего маршрута по умолчанию IPv4 или IPv6; проверьте интернет-интерфейс в OpenWrt."
        return 1
    fi
    if ! dnsmasq --test >/tmp/routewolf-final-dnsmasq.log 2>&1; then
        msgc "$C_RED" "dnsmasq configuration test failed" "Проверка конфигурации dnsmasq завершилась ошибкой"
        tail -n 20 /tmp/routewolf-final-dnsmasq.log 2>/dev/null || true
        return 1
    fi

    # netifd can report WAN ready before dnsmasq reloads its upstream resolvers.
    local dns_ready=0
    for attempt in 1 2 3 4 5 6; do
        if nslookup -type=A -timeout=4 -retry=1 openwrt.org 127.0.0.1 >/tmp/routewolf-final-dns-query.log 2>&1; then
            dns_ready=1
            break
        fi
        [ "$attempt" = 6 ] || sleep 2
    done
    if [ "$dns_ready" != 1 ]; then
        msgc "$C_RED" "Router DNS query failed; configuration syntax alone does not prove internet access." "DNS роутера не разрешает openwrt.org; проверьте DNS провайдера и профиль VPN."
        return 1
    fi

    nft list set inet fw4 vpn_domains >/dev/null 2>&1 || {
        msgc "$C_RED" "nft set vpn_domains is missing" "Отсутствует nft-набор vpn_domains"
        return 1
    }

    if [ "$check_fwmark" = 1 ]; then
    msgc "$C_GREEN" "Persistent rule, runtime rule, WAN default route, dnsmasq and nft set are valid"         "Постоянное и рабочее правила, WAN-маршрут, dnsmasq и nft-набор проверены"
    else
        msgc "$C_GREEN" "WAN, DNS and the nft set are ready. Select a VPN profile in LuCI." \
            "WAN, DNS и nft-набор работают. Выберите профиль VPN в LuCI."
    fi
    return 0
}

VERSION_ID=$(echo "$VERSION" | awk -F. '{print $1}')
ID_LIKE_SAFE=" ${ID:-} ${ID_LIKE:-} ${NAME:-} ${OPENWRT_RELEASE:-} "

case "$VERSION_ID" in
    23|24|25|26) ;;
    *)
        if routewolf_rd05_build; then
            msg 'Xiaomi Mi Router 4A Gigabit RD05 (r0-890a150) detected.' \
                'Обнаружен Xiaomi Mi Router 4A Gigabit RD05 (r0-890a150).'
        elif routewolf_rd03v2_standard; then
            msg 'ADCDS v1.14 Standard detected on Xiaomi AX3000T RD03v2.' \
                'Обнаружена ADCDS v1.14 Standard на Xiaomi AX3000T RD03v2.'
        elif routewolf_rd03v2_repo >/dev/null; then
            msg 'ADCDS v2.1.4 firmware detected on Xiaomi AX3000T RD03v2.' \
                'Обнаружена прошивка ADCDS v2.1.4 на Xiaomi AX3000T RD03v2.'
        elif echo "$ID_LIKE_SAFE" | grep -qiE 'openwrt|x-wrt|xwrt|immortal'; then
            msgc "$C_YELLOW" "Unknown OpenWrt-compatible version ($VERSION). Continuing in experimental mode." "Неизвестная OpenWrt-совместимая версия ($VERSION). Продолжаю в экспериментальном режиме."
        else
            msgc "$C_RED" "Script supports OpenWrt 23.05, 24.10 and experimental 25.x/26.x compatible builds." "Скрипт поддерживает OpenWrt 23.05, 24.10 и экспериментально совместимые 25.x/26.x сборки."
            msg "For older or non-compatible systems use manual configuration." "Для более старых или несовместимых систем используйте ручную настройку."
            exit 1
        fi
    ;;
esac

detect_pkg_manager || exit 1
msgc "$C_BLUE" "Package manager: $PKG_MANAGER" "Пакетный менеджер: $PKG_MANAGER"
router_resource_summary
print_awg_compatibility

msgc "$C_RED" "All actions performed here cannot be rolled back automatically." "Все действия здесь нельзя автоматически откатить назад."
printf "%b========================================%b\n" "$C_BLUE" "$C_RESET"
echo ""

case "${1:-}" in
''|--luci)
    install_luci_mode || exit $?
    finish_doh
    exit 0
    ;;
--console|--reinstall) ;;
*) echo 'Usage: install.sh [--luci|--console|--update]' >&2; exit 2 ;;
esac
if [ -f /usr/share/luci/menu.d/luci-app-routewolf.json ] && [ -t 0 ]; then
    printf '%s' "$(prompt "Hide the RouteWolf LuCI panel? [y/N]: " "Убрать панель RouteWolf из LuCI? [y/N]: ")"
    read -r remove_panel || remove_panel=
    case "$remove_panel" in y|Y|yes|YES) sh "$SCRIPT_DIR/luci-app-routewolf/uninstall.sh" --panel-only || exit 1 ;; esac
fi
migrate_legacy_paths

INSTALL_TOTAL_STEPS=13
INSTALL_STEP=0

run_step "$(prompt "Checking package repository" "Проверка репозитория пакетов")" check_repo || exit 1
run_step "$(prompt "Installing basic components" "Установка базовых компонентов")" add_packages || exit 1
package_helper="$SCRIPT_DIR/luci-app-routewolf/root/usr/libexec/routewolf-ui/components.sh"
packages_before=$(mktemp /tmp/routewolf-install-packages.XXXXXX) || exit 1
sh "$package_helper" snapshot > "$packages_before" || rm -f "$packages_before"
tunnel_result=0
run_step "$(prompt "Selecting and configuring VPN tunnel" "Выбор и настройка VPN-туннеля")" add_tunnel || tunnel_result=$?
if [ -f "$packages_before" ]; then
    sh "$package_helper" record "$packages_before" || :
    rm -f "$packages_before"
fi
[ "$tunnel_result" = 0 ] || exit "$tunnel_result"
run_step "$(prompt "Configuring policy routing mark" "Настройка правила маркировки маршрутизации")" add_mark || exit 1
run_step "$(prompt "Configuring firewall zone" "Настройка firewall-зоны")" add_zone || exit 1
run_step "$(prompt "Showing tunnel notes" "Показ подсказок по туннелю")" show_manual || exit 1
run_step "$(prompt "Creating nft set and mark rule" "Создание nft-набора и правила маркировки")" add_set || exit 1
run_step "$(prompt "Preparing DNS and DHCP" "Подготовка DNS и DHCP")" dnsmasqfull || exit 1
run_step "$(prompt "Configuring dnsmasq confdir" "Настройка dnsmasq confdir")" dnsmasqconfdir || exit 1
run_step "$(prompt "Installing RouteWolf management commands" "Установка команд управления RouteWolf")" install_management_commands || exit 1
run_step "$(prompt "Configuring lists and RouteWolf service" "Настройка списков и сервиса RouteWolf")" add_routewolf || exit 1
run_step "$(prompt "Restarting network" "Перезапуск сети")" /etc/init.d/network restart || exit 1
run_step "Stable runtime and rollback" install_stable_runtime || exit 1
install_project_entrypoints || exit 1
run_step "$(prompt "Final routing verification" "Финальная проверка маршрутизации")" validate_routewolf_installation || exit 1

if [ -n "${ROUTEWOLF_SUB_STAGE:-}" ] && [ "$TUNNEL" = singbox-subscription ]; then
    sh "$SCRIPT_DIR/subscription/install.sh" activate "$ROUTEWOLF_SUB_STAGE" || exit 1
    msg "Subscription status: /etc/routewolf-subscription/controller status" "Проверка подписки: /etc/routewolf-subscription/controller status"
fi

finish_doh
ui_header "$(prompt "Installation completed" "Установка завершена")"
write_installed_version
msgc "$C_GREEN" "RouteWolf is ready." "RouteWolf готов к работе."
msg "Status command: /usr/sbin/routewolf-status.sh" "Команда проверки: /usr/sbin/routewolf-status.sh"
msg "Quick command: rw help" "Быстрая команда: rw help"
