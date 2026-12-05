#!/bin/sh

CONF='/etc/routewolf/watchdog.conf'
[ -f "$CONF" ] && . "$CONF"
TYPE="${WATCHDOG_TYPE:-unknown}"
DEV="${WATCHDOG_DEVICE:-}"
UCI_IFACE="${WATCHDOG_UCI_IFACE:-}"
SERVICE="${WATCHDOG_SERVICE:-}"
TEST_URL="${WATCHDOG_URL:-https://www.youtube.com/generate_204}"
LOG_TAG='RouteWolf-watchdog'
LOCK='/tmp/routewolf-watchdog.lock'
UNHEALTHY='/tmp/routewolf-tunnel-unhealthy'

log() { logger -t "$LOG_TAG" "$*" 2>/dev/null || echo "$LOG_TAG: $*"; }

lock_or_exit() {
    if mkdir "$LOCK" 2>/dev/null; then
        trap 'rmdir "$LOCK" 2>/dev/null' EXIT INT TERM
    else
        exit 0
    fi
}

fail_open_cleanup() {
    # Never change the main WAN default route. Only clear RouteWolf's policy table.
    ip route del blackhole default table vpn metric 42767 >/dev/null 2>&1 || true
    ip -6 route del blackhole default table vpn metric 42767 >/dev/null 2>&1 || true
    ip route flush table vpn >/dev/null 2>&1 || true
}

route_repair() {
    [ -x /usr/sbin/routewolf-route.sh ] && /usr/sbin/routewolf-route.sh >/dev/null 2>&1 && return 0
    [ -x /usr/sbin/domain-routing-route.sh ] && /usr/sbin/domain-routing-route.sh >/dev/null 2>&1 && return 0
    return 0
}

ensure_boot_enabled() {
    case "$TYPE" in
        wg|awg)
            [ -n "$UCI_IFACE" ] || return 0
            uci set network.$UCI_IFACE.auto='1' 2>/dev/null || true
            uci commit network >/dev/null 2>&1 || true
        ;;
        ovpn) /etc/init.d/openvpn enable >/dev/null 2>&1 || true ;;
        singbox|outline) /etc/init.d/sing-box enable >/dev/null 2>&1 || true ;;
    esac
}

restart_selected() {
    reason="$1"
    log "restart $TYPE/$DEV: $reason"
    fail_open_cleanup
    ensure_boot_enabled

    case "$TYPE" in
        wg|awg)
            ifdown "$UCI_IFACE" >/dev/null 2>&1 || true
            sleep 3
            ifup "$UCI_IFACE" >/dev/null 2>&1 || true
        ;;
        ovpn)
            /etc/init.d/openvpn restart >/dev/null 2>&1 || /etc/init.d/openvpn start >/dev/null 2>&1 || true
        ;;
        singbox|outline)
            /etc/init.d/sing-box restart >/dev/null 2>&1 || /etc/init.d/sing-box start >/dev/null 2>&1 || true
        ;;
    esac

    i=0
    while [ "$i" -lt 25 ]; do
        ip link show dev "$DEV" >/dev/null 2>&1 && ip link show dev "$DEV" 2>/dev/null | grep -q 'UP' && break
        sleep 1
        i=$((i+1))
    done
    route_repair
}

iface_ipv4() {
    ip -4 -o addr show dev "$DEV" 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}'
}

check_device() {
    [ -n "$DEV" ] || return 1
    ip link show dev "$DEV" >/dev/null 2>&1 || return 1
    ip link show dev "$DEV" 2>/dev/null | grep -q 'UP' || return 1
    return 0
}

check_awg_connectivity() (
    # RouteWolf's LAN mark is absent from router-originated probes. Give
    # sockets bound to AWG their own IPv4 route, including during recovery.
    local rules routes probe_rule=96 probe_table=196 rule_added=no url
    rules=$(ip -4 rule show 2>/dev/null) || return 2
    if printf '%s\n' "$rules" | grep -Eq '^96:| lookup 196([[:space:]]|$)'; then
        return 2
    fi
    routes=$(ip -4 route show table "$probe_table" 2>/dev/null)
    [ -z "$routes" ] || return 2
    ip -4 route add default dev "$DEV" table "$probe_table" 2>/dev/null || return 2
    cleanup_probe() {
        if [ "$rule_added" = yes ]; then
            ip -4 rule del priority "$probe_rule" oif "$DEV" table "$probe_table" >/dev/null 2>&1 || :
        fi
        ip -4 route del default dev "$DEV" table "$probe_table" >/dev/null 2>&1 || :
    }
    trap cleanup_probe EXIT
    trap 'exit 2' HUP INT TERM
    ip -4 rule add priority "$probe_rule" oif "$DEV" table "$probe_table" 2>/dev/null || return 2
    rule_added=yes

    if command -v curl >/dev/null 2>&1; then
        for url in "$TEST_URL" https://connectivitycheck.gstatic.com/generate_204; do
            curl -4fsS --noproxy '*' --interface "if!$DEV" --connect-timeout 3 --max-time 5 \
                "$url" >/dev/null 2>&1 && return 0
        done
    fi
    ping -I "$DEV" -c 2 -W 4 1.1.1.1 >/dev/null 2>&1
)

check_connectivity() {
    check_device || return 1
    if [ "$TYPE" = awg ]; then
        check_awg_connectivity
        return
    fi
    src="$(iface_ipv4)"

    if command -v curl >/dev/null 2>&1; then
        curl -kfsS --interface "$DEV" --connect-timeout 8 --max-time 15 "$TEST_URL" >/dev/null 2>&1 && return 0
    fi

    if [ -n "$src" ] && command -v wget >/dev/null 2>&1 && wget --help 2>&1 | grep -q -- '--bind-address'; then
        if wget --help 2>&1 | grep -q -- '--no-check-certificate'; then
            wget --no-check-certificate --bind-address="$src" -T 15 -q -O /dev/null "$TEST_URL" >/dev/null 2>&1 && return 0
        else
            wget --bind-address="$src" -T 15 -q -O /dev/null "$TEST_URL" >/dev/null 2>&1 && return 0
        fi
    fi

    ping -I "$DEV" -c 2 -W 4 1.1.1.1 >/dev/null 2>&1 && return 0
    return 1
}

check_or_defer() {
    local result=0
    check_connectivity || result=$?
    if [ "$result" -eq 2 ]; then
        log "could not establish an isolated AmneziaWG probe for $DEV; health check deferred"
        exit 0
    fi
    return "$result"
}

status() {
    echo "=== RouteWolf universal watchdog ==="
    echo "type: $TYPE"
    echo "device: $DEV"
    echo "service: $SERVICE"
    echo "test: $TEST_URL"
    echo "boot service: enabled by installer"
    echo "schedule: every ${WATCHDOG_INTERVAL_MIN:-30} minutes"
    echo "=== interface ==="
    ip addr show dev "$DEV" 2>/dev/null || echo "$DEV not found"
    echo "=== main WAN default (must remain available) ==="
    ip route show default 2>/dev/null || true
    echo "=== RouteWolf vpn table ==="
    ip route show table vpn 2>/dev/null || true
    echo "=== last watchdog log ==="
    logread 2>/dev/null | grep "$LOG_TAG" | tail -n 40 || true
}

configured() {
    case "$TYPE" in awg|wg|ovpn|singbox|outline) ;; *) return 1 ;; esac
    [ -n "$DEV" ]
}

wan_ready() {
    ip -4 route show table main default 2>/dev/null | grep -q '^default'
}

wan_event() {
    # Do not react to our own AWG ifup events, or to an unrelated LAN update.
    case "${1:-}" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    case "$(uci -q get "network.$1.proto" 2>/dev/null)" in
        pppoe|ppp|dhcp|static) ;; *) return 1 ;;
    esac
    event_device=$(ubus call "network.interface.$1" status 2>/dev/null | jsonfilter -e '@.l3_device')
    [ -n "$event_device" ] || return 1
    ip -4 route show table main default 2>/dev/null |
        awk -v device="$event_device" '{for(i=1;i<NF;i++) if($i=="dev" && $(i+1)==device) found=1} END{exit !found}'
}

run_check() {
    # Cron also runs for manual profiles which have no watchdog.
    configured || return 0
    lock_or_exit
    [ "${1:-}" != boot ] || sleep 30
    # PPP negotiation can outlast boot or a network restart. A missing WAN
    # route is not evidence that AWG needs restarting.
    if ! wan_ready; then
        printf '%s\n' "$DEV" > "$UNHEALTHY"
        fail_open_cleanup
        log 'WAN default route unavailable; tunnel recovery deferred until WAN returns'
        return 0
    fi
    ensure_boot_enabled
    route_repair

    if check_or_defer; then rm -f "$UNHEALTHY"; route_repair; exit 0; fi
    sleep 10
    if check_or_defer; then rm -f "$UNHEALTHY"; route_repair; exit 0; fi

    # A WG device may stay UP even when the peer/IP is unavailable.
    # Keep table vpn empty until an actual data-plane check succeeds.
    printf '%s\n' "$DEV" >"$UNHEALTHY"

    restart_selected 'two connectivity checks failed'
    if check_or_defer; then
        rm -f "$UNHEALTHY"
        route_repair
        log "recovered: $TYPE/$DEV works after restart"
        exit 0
    fi

    fail_open_cleanup
    log "error: $TYPE/$DEV still unavailable after restart; WAN left in fail-open mode"
    exit 1
}

case "$1" in
    wan-up)
        wan_event "${2:-}" || exit 0
        run_check
    ;;
    status) status ;;
    restart)
        configured || exit 0
        lock_or_exit
        restart_selected 'manual request'
        status
    ;;
    boot)
        run_check boot
    ;;
    check|test|"") run_check ;;
    *) echo "Usage: $0 [check|status|restart|boot]"; exit 1 ;;
esac
