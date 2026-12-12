#!/bin/sh
# Keep the kernel's WAN default outside sing-box. Only a live health lease
# marks new LAN packets for the dedicated policy route.
set -u
umask 077
state=/etc/routewolf-subscription
runtime=/var/run/routewolf-subscription
helper=$state/subscription
engine=/etc/init.d/routewolf-subscription-engine
service=/etc/init.d/routewolf-subscription
table=routewolf_subscription
rule_table=190
priority=92
mark=0x02000000
device=rwsub0

subscription_schedule=/usr/libexec/routewolf-ui/subscription-refresh.sh
if [ -r "$subscription_schedule" ]; then
    . "$subscription_schedule"
else
    subscription_refresh_due() { [ "$(($1-$2))" -ge 3600 ]; }
fi

log() { logger -t routewolf-subscription "$*"; }
result() {
    if [ "$(cat "$runtime/status" 2>/dev/null)" != "$1" ]; then
        printf '%s\n' "$1" > "$runtime/status"
        log "$1"
    fi
}

clear_lease() {
    nft flush set inet "$table" active_lans >/dev/null 2>&1 || true
}

remove_routing() {
    clear_lease
    nft delete table inet "$table" >/dev/null 2>&1 || true
    for family in -4 -6; do
        ip "$family" rule del priority "$priority" fwmark "$mark/$mark" table "$rule_table" >/dev/null 2>&1 || true
        ip "$family" route del default dev "$device" table "$rule_table" >/dev/null 2>&1 || true
    done
}

build_table() {
    routewolf_match=
    inverse_ipv6=
    case "$mode" in
        routewolf) routewolf_match='meta mark & 0x1 == 0x1' ;;
        inverse)
            routewolf_match='meta mark & 0x1 == 0'
            if ! grep -Fxq "IPV6_SUPPORT='1'" /etc/routewolf/user.conf; then
                inverse_ipv6='meta nfproto ipv6 return'
            fi
            ;;
    esac
    nft -f - <<EOF
table inet $table {
    set active_lans {
        type ifname
        flags timeout
        timeout 18s
    }
    chain route_lan {
        type filter hook prerouting priority -145; policy accept;
        iifname != @active_lans return
        fib daddr type local return
        ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 } return
        ip6 daddr != 2000::/3 return
        $inverse_ipv6
        # Keep destinations on directly connected LAN/VLANs on the main route.
        fib daddr oifname "$lan" return
        $routewolf_match meta mark set meta mark | $mark
    }
}
EOF
}

ensure_policy() {
    family=$1
    current=$(ip "$family" rule show | awk -v prio="$priority:" '$1 == prio')
    if [ -z "$current" ]; then
        ip "$family" rule add priority "$priority" fwmark "$mark/$mark" table "$rule_table" || return 1
    elif ! printf '%s\n' "$current" | grep -Eq '^92:.* fwmark 0x2000000/0x2000000 lookup 190[[:space:]]*$'; then
        return 1
    fi
    ip "$family" route replace default dev "$device" table "$rule_table"
}

renew_lease() {
    lan=$(ubus call network.interface.lan status | jsonfilter -e '@.l3_device')
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    ip link show dev "$device" >/dev/null 2>&1 || return 1
    if [ "${last_lan:-}" != "$lan" ]; then
        nft delete table inet "$table" >/dev/null 2>&1 || true
    fi
    nft list table inet "$table" >/dev/null 2>&1 || build_table || return 1
    last_lan=$lan
    ensure_policy -4 || return 1
    # Disable dual-stack diversion if the kernel's IPv6 path is unavailable.
    if [ -e /proc/net/ipv6_route ]; then ensure_policy -6 || return 1; fi
    nft -f - <<EOF
flush set inet $table active_lans
add element inet $table active_lans { "$lan" timeout 18s }
EOF
}

proxy_health() {
    if [ "$backend" != xray ]; then
        "$helper" health "$state/config.json" "$state/token" "$1"
        return "$?"
    fi
    xray_health "$state/token" 18683
}

xray_health() {
    local token code url
    token=$(cat "$1") || return 11
    printf '%s\n' "$token" | grep -Eq '^[0-9a-f]{48}$' || return 11
    if grep -q '"rw-node-check-1"' "${1%/*}/config.json"; then
        xray_select "$1" "$2" "$token"
        return
    fi
    if xray_preferred "$1" "$2" "$token"; then return 0; fi
    for url in https://cp.cloudflare.com/generate_204 https://connectivitycheck.gstatic.com/generate_204; do
        code=$(printf 'proxy-user = "routewolf:%s"\n' "$token" |
            curl --config - --proxy "socks5h://127.0.0.1:$2" --noproxy '' \
                --silent --max-time 4 --output /dev/null --write-out '%{http_code}' "$url") ||
            { [ "$?" -ne 7 ] || return 11; continue; }
        [ "$code" != 204 ] || return 0
    done
    return 10
}

xray_preferred() {
    local config marker api probe tag desired pid current code
    case "$2" in
        18683) api=18687; probe=18685; marker="$runtime/preferred-node" ;;
        18684) api=18688; probe=18686; marker=/var/run/routewolf-ui-backup/preferred-node ;;
        *) return 1 ;;
    esac
    config="${1%/*}/config.json"
    grep -q '"rw-preferred-check"' "$config" || return 1
    tag=$(jsonfilter -i "$config" -e '@.routing.rules[@.ruleTag="rw-preferred"].outboundTag')
    printf '%s\n' "$tag" | grep -Eq '^rw-vless-[0-9]+$' || return 1
    pid=$(pidof xray) || return 1
    current=$(cat "$marker" 2>/dev/null || :)
    desired=auto
    code=$(printf 'proxy-user = "routewolf:%s"\n' "$3" |
        curl --config - --proxy "socks5h://127.0.0.1:$probe" --noproxy '' \
            --silent --max-time 3 --output /dev/null --write-out '%{http_code}' \
            https://cp.cloudflare.com/generate_204) || code=
    [ "$code" != 204 ] || desired=$tag
    if [ "$current" != "$pid:$desired" ]; then
        local override=$desired
        [ "$desired" != auto ] || override=-r
        xray api bo --server="127.0.0.1:$api" --timeout=2 -b rw-vless "$override" >/dev/null 2>&1 || return 1
        printf '%s\n' "$pid:$desired" > "$marker"
    fi
    [ "$desired" != auto ]
}

xray_select() (
    local config api marker pid current preferred tag port selected tests pids count order secret
    secret=$3
    config="${1%/*}/config.json"
    case "$2" in
        18683) api=18687; marker="$runtime/selected-node" ;;
        18684) api=18688; marker=/var/run/routewolf-ui-backup/selected-node ;;
        *) return 11 ;;
    esac
    pid=$(pidof xray) || return 11
    current=$(cat "$marker" 2>/dev/null || :)
    if [ "${current%%:*}" = "$pid" ]; then
        current=${current#*:}
    else
        current=
    fi
    probe_timeout=2
    # Give a fresh process time for the first transport and TLS handshakes.
    [ -n "$current" ] || probe_timeout=6
    preferred=$(jsonfilter -i "$config" -e '@.routing.rules[@.ruleTag="rw-preferred"].outboundTag')
    order=$(jsonfilter -i "$config" -e '@.outbounds[*].tag' | grep -E '^rw-vless-[0-9]+$')
    [ -n "$order" ] || return 11
    selected=
    probe_node() {
        local target=$1 rule endpoint response
        rule=$(jsonfilter -i "$config" -e "@.routing.rules[@.outboundTag='$target'].ruleTag" | grep '^rw-node-check-' | head -n1)
        [ -n "$rule" ] || return 1
        endpoint=$(jsonfilter -i "$config" -e "@.inbounds[@.tag='$rule'].port")
        case "$endpoint" in 188[0-9][0-9]|189[0-9][0-9]) ;; *) return 1 ;; esac
        for target in https://cp.cloudflare.com/generate_204 https://connectivitycheck.gstatic.com/generate_204; do
            response=$(printf 'proxy-user = "routewolf:%s"\n' "$2" |
                curl --config - --proxy "socks5h://127.0.0.1:$endpoint" --noproxy '' \
                    --silent --max-time "$probe_timeout" --output /dev/null --write-out '%{http_code}' "$target") || continue
            [ "$response" != 204 ] || return 0
        done
        return 1
    }
    # Keep a healthy selection. Probe the preferred node first for recovery.
    for tag in $preferred $current; do
        printf '%s\n' "$order" | grep -Fxq "$tag" || continue
        if probe_node "$tag" "$secret"; then selected=$tag; break; fi
    done
    if [ -z "$selected" ]; then
        tests=$(mktemp -d /tmp/routewolf-node-probe.XXXXXX) || return 11
        trap 'rm -rf "$tests"' EXIT
        pids=
        count=0
        for tag in $order; do
            (if probe_node "$tag" "$secret"; then touch "$tests/$tag"; fi) &
            pids="$pids $!"
            count=$((count+1))
            if [ "$count" -ge 8 ]; then
                for port in $pids; do wait "$port" || :; done
                for tag in $order; do [ ! -f "$tests/$tag" ] || { selected=$tag; break; }; done
                [ -z "$selected" ] || break
                pids=
                count=0
            fi
        done
        for port in $pids; do wait "$port" || :; done
        for tag in $order; do [ ! -f "$tests/$tag" ] || { selected=$tag; break; }; done
    fi
    [ -n "$selected" ] || return 10
    if [ "$current" != "$selected" ]; then
        xray api bo --server="127.0.0.1:$api" --timeout=2 -b rw-vless "$selected" >/dev/null 2>&1 || return 11
        printf '%s\n' "$pid:$selected" > "$marker"
    fi
)

wait_ready() {
    attempts=0
    while [ "$attempts" -lt 6 ]; do
        if ip link show dev "$device" >/dev/null 2>&1 &&
            proxy_health ready; then
            return 0
        fi
        sleep 1
        attempts=$((attempts+1))
    done
    return 1
}

refresh() (
    # Network I/O and config validation run alongside the health checks.
    stage=$(mktemp -d "$state/.refresh.XXXXXX") || exit 1
    trap 'rm -rf "$stage"' EXIT
    trap 'exit 1' HUP INT TERM
    "$helper" fetch "$state/source" > "$stage/input" || { log "Subscription download failed; keeping the previous configuration"; exit 1; }
    render=render
    [ "$backend" != xray ] || render=render-xray
    engine_mode=$mode
    [ "$mode" != inverse ] || engine_mode=full
    "$helper" "$render" "$stage/input" "$state/token" "$engine_mode" "$stage/config.json" ||
        { log "Subscription could not be imported; keeping the previous configuration"; exit 1; }
    if [ -x /usr/libexec/routewolf-ui/nodes.sh ]; then
        /usr/libexec/routewolf-ui/nodes.sh apply "$stage/config.json" "$(uci -q get routewolf_ui.ui.active_profile || :)" "$backend" primary || exit 1
    fi
    cmp -s "$stage/config.json" "$state/config.json" && exit 0
    if [ "$backend" = xray ]; then
        xray run -test -c "$stage/config.json" >/dev/null 2>&1
    else
        sing-box check -c "$stage/config.json" >/dev/null 2>&1
    fi || {
        log "Updated configuration was rejected by the active engine; keeping the previous configuration"
        exit 1
    }

    mv "$stage/config.json" "$state/candidate.json"
)

restore_previous() {
    mv "$state/previous.json" "$state/config.json" || return 1
    "$engine" restart >/dev/null 2>&1
}

apply_candidate() {
    clear_lease
    cp "$state/config.json" "$state/previous.tmp" &&
        mv "$state/previous.tmp" "$state/previous.json" || return 1
    if mv "$state/candidate.json" "$state/config.json" &&
        "$engine" restart >/dev/null 2>&1 && wait_ready; then
        rm -f "$state/previous.json"
        log "Subscription updated"
        return 0
    fi
    log "Updated engine failed to start; restoring the previous configuration"
    restore_previous
}

monotonic_seconds() { cut -d. -f1 /proc/uptime; }

monitor() {
    mode=$(cat "$state/mode") || exit 1
    backend=sing-box
    if grep -qx xray "$state/engine" 2>/dev/null; then backend=xray; fi
    mkdir -p "$runtime"
    remove_routing
    if [ -f "$state/previous.json" ]; then
        restore_previous || exit 1
    fi
    refresh_pid=
    trap 'clear_lease; [ -z "$refresh_pid" ] || kill "$refresh_pid" 2>/dev/null || true; exit' HUP INT TERM
    now=$(monotonic_seconds)
    last_refresh=$now
    next_restart=$now
    failures=0
    leased=no
    while :; do
        if [ ! -x /etc/init.d/routewolf ]; then
            remove_routing
            "$engine" stop >/dev/null 2>&1 || true
            "$engine" disable >/dev/null 2>&1 || true
            "$service" disable >/dev/null 2>&1 || true
            result "WAN fallback: RouteWolf is uninstalled"
            exit 0
        fi
        now=$(monotonic_seconds)
        if [ -n "$refresh_pid" ] && ! kill -0 "$refresh_pid" 2>/dev/null; then
            wait "$refresh_pid" || log "Subscription check failed; keeping the previous configuration"
            refresh_pid=
        fi
        if [ -f "$state/candidate.json" ]; then
            apply_candidate || true
        fi
        if [ -z "$refresh_pid" ] && grep -q '^https://' "$state/source" &&
            subscription_refresh_due "$now" "$last_refresh" "$runtime/refresh-request"; then
            rm -f "$runtime/refresh-request"
            refresh &
            refresh_pid=$!
            last_refresh=$now
        fi
        status=11
        if ip link show dev "$device" >/dev/null 2>&1; then
            proxy_health select
            status=$?
        fi
        if [ "$status" -eq 0 ] && renew_lease; then
            leased=yes
            failures=0
            result "Proxy available"
        elif [ "$status" -eq 10 ] && [ "$leased" = yes ] && [ "$failures" -eq 0 ]; then
            # A single remote HTTPS probe failure can be transient. Keep only
            # the existing timed lease, so a stalled monitor still fails open.
            failures=1
        else
            clear_lease
            leased=no
            case "$status" in
                10)
                    result "WAN fallback: no reachable proxy"
                    if [ "$backend" = xray ]; then
                        failures=$((failures+1))
                        now=$(monotonic_seconds)
                        if [ "$failures" -ge 4 ] && [ "$now" -ge "$next_restart" ]; then
                            "$engine" restart >/dev/null 2>&1 || true
                            next_restart=$((now+45))
                            failures=0
                        fi
                    fi
                    ;;
                11)
                    result "WAN fallback: $backend unavailable"
                    now=$(monotonic_seconds)
                    if [ "$now" -ge "$next_restart" ]; then
                        "$engine" restart >/dev/null 2>&1 || true
                        next_restart=$((now+45))
                    fi
                    ;;
                *) result "WAN fallback: subscription policy unavailable" ;;
            esac
        fi
        sleep 4
    done
}

stop() {
    remove_routing
    rm -f "$runtime/status"
}

case "${1:-}" in
    monitor) monitor ;;
    health-xray)
        case "${2:-}:${3:-}" in
            /etc/routewolf-ui/backup-proxy/token:18684) xray_health "$2" "$3" ;;
            *) exit 2 ;;
        esac
        ;;
    stop) stop ;;
    status)
        cat "$runtime/status" 2>/dev/null || printf '%s\n' 'Subscription monitor is stopped'
        ;;
    *) exit 2 ;;
esac
