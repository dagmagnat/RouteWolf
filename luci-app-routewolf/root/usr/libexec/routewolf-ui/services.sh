#!/bin/sh
# Optional IPv4 service routing. No WAN defaults, DNS upstreams or Wi-Fi changes.
set -eu
umask 077
lib=/usr/libexec/routewolf-ui
state=/etc/routewolf-ui/services
run=/var/run/routewolf-services
table=routewolf_services
dns=/tmp/dnsmasq.d/routewolf-services.conf

get() { uci -q get "routewolf_ui.$1" || :; }
id_ok() { case "$1" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac; [ "${#1}" -le 64 ]; }
category_ok() { case "$1" in youtube|telegram|meta|ai|discord|4pda) return 0 ;; esac; return 1; }
service_device() {
    local proto
    proto=$(get "$1.protocol")
    case "$proto" in amneziawg) printf aws ;; wireguard) printf wgs ;; *) return 1 ;; esac
    printf '%s\n' "$(printf '%s' "$1" | sha256sum | cut -c1-8)"
}

build_plan() {
    local dest=$1 section category target profiles count=0 all= seen=' '
    : > "$dest/plan"
    for section in $(uci -q -X show routewolf_ui | sed -n 's/^routewolf_ui\.\([a-zA-Z0-9_]*\)=service$/\1/p'); do
        [ "$(get "$section.enabled")" = 1 ] || continue
        category=$(get "$section.category"); category_ok "$category" || return 1
        case "$seen" in *" $category "*) echo 'Duplicate enabled service category.' >&2; return 1 ;; esac
        seen="$seen$category "
        count=$((count+1)); [ "$count" -le 6 ] || return 1
        target=$(get "$section.target")
        profiles=
        case "$target" in
            main|wan) ;;
            pool)
                profiles=$(get "$section.profiles")
                [ -n "$profiles" ] || return 1
                set -- $profiles; [ "$#" -le 3 ] || return 1
                for profile in "$@"; do
                    id_ok "$profile" && [ "$(get "$profile")" = profile ] || return 1
                    [ -z "$(get "$profile.existing_ref")" ] || return 1
                    [ "$(get "$profile.disabled")" != 1 ] || return 1
                    service_device "$profile" >/dev/null || return 1
                    case " $all " in *" $profile "*) ;; *) all="$all $profile" ;; esac
                done
                ;;
            *) return 1 ;;
        esac
        printf '%s|%s|%s|%s\n' "$count" "$category" "$target" "$profiles" >> "$dest/plan"
    done
    # Keep weak routers on native kernel tunnels; no extra proxy engines.
    set -- $all
    [ "$#" -le 4 ] || { echo 'At most four separate service tunnel profiles.' >&2; return 1; }
    printf '%s\n' $all > "$dest/profiles"
}

render() {
    local path=$1 lan=$2 i category target profiles kind source file item marks
    case "$lan" in ''|*[!A-Za-z0-9_.-]*) return 1 ;; esac
    : > "$path/dns.conf"
    printf 'table inet %s {\n' "$table" > "$path/body.nft"
    printf 'chain classify { type filter hook prerouting priority -139; policy accept;\niifname != "%s" return\nmeta nfproto != ipv4 return\nfib daddr type local return\nip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4 } return\n' "$lan" > "$path/chain"
    while IFS='|' read -r i category target profiles; do
        [ "$target" != main ] || continue
        for kind in domains ipv4; do
            source="/etc/routewolf/lists/$kind.lst"
            [ -s "$source" ] || source="/usr/share/routewolf/library/$kind.lst"
            [ -s "$source" ] || { echo 'Service library is missing.' >&2; return 1; }
            LC_ALL=C awk -v group="$category" -v offset=0 -v limit=20000 -f "$lib/library.awk" "$source" > "$path/$kind.page"
            awk 'NF==2 {print $2}' "$path/$kind.page" > "$path/$kind"
        done
        [ -s "$path/domains" ] || [ -s "$path/ipv4" ] || { echo 'Selected category has no entries.' >&2; return 1; }
        printf 'set d%s { type ipv4_addr; }\nset i%s { type ipv4_addr; flags interval; auto-merge;' "$i" "$i" >> "$path/body.nft"
        if [ -s "$path/ipv4" ]; then
            printf ' elements = { %s };' "$(awk 'NR>1 {printf ","} {printf "%s",$0}' "$path/ipv4")" >> "$path/body.nft"
        fi
        printf ' }\nset live%s { type ifname; flags timeout; timeout 35s; }\n' "$i" >> "$path/body.nft"
        while IFS= read -r item; do printf 'nftset=/%s/4#inet#%s#d%s\n' "$item" "$table" "$i"; done < "$path/domains" >> "$path/dns.conf"
        printf 'chain use%s {\nmeta mark set meta mark & 0x8100fffe\n' "$i" >> "$path/body.nft"
        if [ "$target" = wan ]; then
            printf 'meta mark set meta mark | 0x40000000\n' >> "$path/body.nft"
        else
            marks=$(printf '0x%08x' "$((0x10000000+i*65536))")
            printf 'meta mark set meta mark | %s\niifname @live%s meta mark set meta mark | 0x20000000\n' "$marks" "$i" >> "$path/body.nft"
        fi
        printf '}\n' >> "$path/body.nft"
        printf 'ip daddr @d%s goto use%s\nip daddr @i%s goto use%s\n' "$i" "$i" "$i" "$i" >> "$path/chain"
    done < "$path/plan"
    cat "$path/chain" >> "$path/body.nft"
    printf '}\n}\n' >> "$path/body.nft"
}

policy() {
    local i mark
    if [ ! -f "$state/owned" ]; then
        for i in 219 221 222 223 224 225 226; do
            [ -z "$(ip -4 route show table "$i" 2>/dev/null)" ] || { echo 'Service routing table is already occupied.' >&2; return 1; }
        done
        if ip -4 rule show | grep -Eq '^(79|80|81):'; then
            echo 'Service rule priority is already occupied.' >&2
            return 1
        fi
        mkdir -p "$state"
        touch "$state/owned"
    fi
    ip -4 route replace blackhole default table 219
    ip -4 rule show | grep -q '^79:.*fwmark 0x40000000/0x40000000 lookup main' || ip -4 rule add priority 79 fwmark 0x40000000/0x40000000 table main
    ip -4 rule show | grep -q '^81:.*fwmark 0x10000000/0x10000000 lookup 219' || ip -4 rule add priority 81 fwmark 0x10000000/0x10000000 table 219
    for i in 1 2 3 4 5 6; do
        mark=$(printf '0x%08x' "$((0x30000000+i*65536))")
        ip -4 route replace blackhole default metric 32760 table "$((220+i))"
        ip -4 rule show | grep -q "^80:.*fwmark $mark/0x30ff0000 lookup $((220+i))" ||
            ip -4 rule add priority 80 fwmark "$mark/0x30ff0000" table "$((220+i))"
    done
}

load_policy() {
    local path=$1
    policy || return 1
    {
        nft list table inet "$table" >/dev/null 2>&1 && printf 'delete table inet %s\n' "$table"
        cat "$path/body.nft"
    } > "$path/transaction.nft"
    nft -c -f "$path/transaction.nft" && nft -f "$path/transaction.nft"
}

prepare() (
    [ "$(get ui.services_enabled)" = 1 ] || { /etc/init.d/routewolf-ui-services disable; /etc/init.d/routewolf-ui-services stop; exit 0; }
    mkdir -p "$state" "$run"
    [ ! -e /etc/routewolf-ui/paused-route.conf ] && [ ! -e /etc/routewolf-ui/paused-singbox ] || return 1
    local draft lan profile dev old=0 monitor_paused=0
    draft=$(mktemp -d /tmp/routewolf-services.XXXXXX)
    cleanup_prepare() {
        if [ "$monitor_paused" = 1 ]; then /etc/init.d/routewolf-ui-services start >/dev/null 2>&1 || :; fi
        rm -rf "$draft"
    }
    trap cleanup_prepare EXIT
    trap 'exit 1' HUP INT TERM
    build_plan "$draft" || exit 1
    lan=$(ubus call network.interface.lan status | jsonfilter -e '@.l3_device')
    render "$draft" "$lan" || exit 1
    while read -r profile; do
        [ -n "$profile" ] || continue
        dev=$(service_device "$profile")
        if [ "$(uci -q get "network.$dev.routewolf_ui_service" || :)" != 1 ] ||
           [ "$(get "$profile.config" | sha256sum | cut -d' ' -f1)" != "$(cat "$state/$profile.revision" 2>/dev/null || :)" ]; then
            awk '/^MemAvailable:/{exit !($2>=8192)}' /proc/meminfo || exit 1
            "$lib/profiles.sh" service "$profile" || exit 1
            get "$profile.config" | sha256sum | cut -d' ' -f1 > "$state/$profile.revision"
        fi
    done < "$draft/profiles"
    [ ! -f "$state/profiles" ] || cp "$state/profiles" "$draft/old.profiles"
    [ ! -f "$state/body.nft" ] || { cp "$state/body.nft" "$draft/old.nft"; old=1; }
    [ ! -f "$dns" ] || cp "$dns" "$draft/old.conf"
    # Freeze pool selection while replacing category IDs and their policy.
    # Deleting the procd instance does not call stop_service: old leases expire
    # safely if staging takes too long. A failed transaction resumes the old plan.
    if /etc/init.d/routewolf-ui-services running >/dev/null 2>&1; then
        ubus call service delete '{"name":"routewolf-ui-services"}' >/dev/null || exit 1
        monitor_paused=1
    fi
    if ! load_policy "$draft"; then exit 1; fi
    mkdir -p /tmp/dnsmasq.d
    cp "$draft/dns.conf" "$dns"
    if ! dnsmasq --test --conf-file=/dev/null --conf-dir=/tmp/dnsmasq.d >/dev/null 2>&1 || ! /etc/init.d/dnsmasq restart; then
        if [ -f "$draft/old.conf" ]; then cp "$draft/old.conf" "$dns"; else rm -f "$dns"; fi
        nft delete table inet "$table" >/dev/null 2>&1 || :
        [ "$old" = 0 ] || nft -f "$draft/old.nft"
        /etc/init.d/dnsmasq restart >/dev/null 2>&1 || :
        exit 1
    fi
    for file in body.nft dns.conf plan profiles; do cp "$draft/$file" "$state/$file.new"; mv "$state/$file.new" "$state/$file"; done
    if [ -f "$draft/old.profiles" ]; then
        while read -r profile; do
            [ -n "$profile" ] || continue
            grep -Fxq "$profile" "$state/profiles" && continue
            dev=$(service_device "$profile") || continue
            [ "$(uci -q get "network.$dev.routewolf_ui_service" || :)" != 1 ] || ifdown "$dev" >/dev/null 2>&1 || :
        done < "$draft/old.profiles"
    fi
    date +%s > "$state/applied"
    printf '%s\n' "$lan" > "$state/lan"
    /etc/init.d/routewolf-ui-services enable
    /etc/init.d/routewolf-ui-services restart
    monitor_paused=0
)

healthy() {
    local dev=$1 tool newest now
    case "$dev" in aws*) tool=awg ;; wgs*) tool=wg ;; *) return 1 ;; esac
    newest=$("$tool" show "$dev" latest-handshakes 2>/dev/null | awk '$2>t {t=$2} END {print t+0}')
    now=$(date +%s)
    [ "$newest" -gt 0 ] && [ "$newest" -le "$now" ] && [ "$((now-newest))" -le 180 ]
}

monitor() {
    mkdir -p "$run"
    local profile dev i category target profiles current chosen failures
    while :; do
        if ! nft list table inet "$table" >/dev/null 2>&1; then
            if ! load_policy "$state"; then sleep 10; continue; fi
        fi
        while read -r profile; do
            [ -n "$profile" ] || continue
            dev=$(service_device "$profile") || continue
            [ -d "/sys/class/net/$dev" ] || ifup "$dev" >/dev/null 2>&1 || :
        done < "$state/profiles"
        while IFS='|' read -r i category target profiles; do
            [ "$target" = pool ] || continue
            current=$(cat "$run/$i.selected" 2>/dev/null || :)
            chosen=
            if [ -n "$current" ] && healthy "$current"; then
                chosen=$current
                rm -f "$run/$i.failures"
            else
                failures=$(cat "$run/$i.failures" 2>/dev/null || echo 0)
                failures=$((failures+1)); printf '%s\n' "$failures" > "$run/$i.failures"
                nft flush set inet "$table" "live$i" >/dev/null 2>&1 || :
                if [ -z "$current" ] || [ "$failures" -ge 2 ]; then
                    for profile in $profiles; do
                        dev=$(service_device "$profile") || continue
                        if healthy "$dev"; then chosen=$dev; break; fi
                    done
                fi
            fi
            if [ -n "$chosen" ]; then
                ip -4 route replace default dev "$chosen" metric 10 table "$((220+i))" || continue
                printf '%s\n' "$chosen" > "$run/$i.selected"
                printf 'flush set inet %s live%s\nadd element inet %s live%s { "%s" timeout 35s }\n' "$table" "$i" "$table" "$i" "$(cat "$state/lan")" | nft -f - >/dev/null 2>&1 || :
            fi
        done < "$state/plan"
        sleep 10
    done
}

stop() {
    local i mark profile dev
    nft delete table inet "$table" >/dev/null 2>&1 || :
    if [ -f "$dns" ]; then
        rm -f "$dns"
        /etc/init.d/dnsmasq restart >/dev/null 2>&1 || :
    fi
    [ -f "$state/owned" ] || return 0
    while ip -4 rule del priority 79 fwmark 0x40000000/0x40000000 table main 2>/dev/null; do :; done
    while ip -4 rule del priority 81 fwmark 0x10000000/0x10000000 table 219 2>/dev/null; do :; done
    for i in 1 2 3 4 5 6; do
        mark=$(printf '0x%08x' "$((0x30000000+i*65536))")
        while ip -4 rule del priority 80 fwmark "$mark/0x30ff0000" table "$((220+i))" 2>/dev/null; do :; done
        ip -4 route flush table "$((220+i))" >/dev/null 2>&1 || :
    done
    ip -4 route flush table 219 >/dev/null 2>&1 || :
    if [ -f "$state/profiles" ]; then
        while read -r profile; do
            [ -n "$profile" ] || continue
            dev=$(service_device "$profile") || continue
            [ "$(uci -q get "network.$dev.routewolf_ui_service" || :)" != 1 ] || ifdown "$dev" >/dev/null 2>&1 || :
        done < "$state/profiles"
    fi
    rm -f "$run"/*.selected "$run"/*.failures
}

case "${1:-}" in
    apply) prepare ;;
    restore)
        [ -s "$state/plan" ] || exit 0
        mkdir -p "$run" /tmp/dnsmasq.d
        if ! nft list table inet "$table" >/dev/null 2>&1; then load_policy "$state"; fi
        cp "$state/dns.conf" "$dns"
        dnsmasq --test --conf-file=/dev/null --conf-dir=/tmp/dnsmasq.d >/dev/null 2>&1
        /etc/init.d/dnsmasq restart
        ;;
    monitor) monitor ;;
    stop) stop ;;
    *) exit 2 ;;
esac
