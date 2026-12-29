#!/bin/sh
# Explicit allowlist: never include UCI dumps, keys, provider URLs or raw logs.
set +u
. /usr/share/libubox/jshn.sh
lib=/usr/libexec/routewolf-ui
get() { uci -q get "routewolf_ui.$1" || :; }
number() { case "$1" in ''|*[!0-9]*) echo 0 ;; *) printf '%s\n' "$1" ;; esac; }
watchdog=/usr/sbin/routewolf-watchdog.sh
uplinks4=$("$watchdog" uplinks 4 2>/dev/null) || uplinks4=
uplinks6=$("$watchdog" uplinks 6 2>/dev/null) || uplinks6=

add_uplinks() {
    local device
    json_add_array "$1"
    for device in $2; do json_add_string '' "$device"; done
    json_close_array
}

dns_probe() {
    if ! command -v nslookup >/dev/null 2>&1; then
        echo not_tested
    elif nslookup -type=A -timeout=4 -retry=1 openwrt.org 127.0.0.1 >/dev/null 2>&1; then
        echo ok
    else
        echo failed
    fi
}

https_probe() {
    local family=$1 device=$2
    if [ -z "$device" ]; then
        echo no_route
    elif ! command -v curl >/dev/null 2>&1; then
        echo not_tested
    elif curl "-$family" -fsS --noproxy '*' --interface "if!$device" \
        --connect-timeout 3 --max-time 5 -o /dev/null https://openwrt.org/ 2>/dev/null; then
        echo ok
    else
        echo failed
    fi
}
json_init
json_add_int format 1
json_add_int timestamp "$(date +%s)"
channel=$(cat /etc/routewolf/channel 2>/dev/null || echo main)
case "$channel" in main|testing) ;; *) channel=unknown ;; esac
json_add_string channel "$channel"
json_add_object resources
json_add_int total_kib "$(awk '/^MemTotal:/{print $2}' /proc/meminfo)"
json_add_int available_kib "$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)"
json_add_int uptime_seconds "$(cut -d. -f1 /proc/uptime)"
json_add_int connections "$(number "$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null)")"
json_close_object
json_add_object connectivity
json_add_boolean wan_default "$(if [ -n "$uplinks4$uplinks6" ]; then echo 1; else echo 0; fi)"
add_uplinks ipv4_devices "$uplinks4"
add_uplinks ipv6_devices "$uplinks6"
json_add_array provider_checks
if [ -r /tmp/routewolf-wan-status ]; then
    now=$(date +%s)
    while read -r family device kind result stamp; do
        case "$family" in 4) current=$uplinks4 ;; 6) current=$uplinks6 ;; *) continue ;; esac
        printf '%s\n' "$current" | grep -Fxq -- "$device" || continue
        case "$stamp" in ''|*[!0-9]*) continue ;; esac
        [ "$stamp" -le "$now" ] && [ "$((now - stamp))" -le 1000 ] || continue
        case "$result" in ping|https|failed) ;; *) continue ;; esac
        info=$(ubus call network.interface dump 2>/dev/null | jsonfilter \
            -e "@.interface[@.l3_device=\"$device\"].interface" \
            -e "@.interface[@.l3_device=\"$device\"].proto" 2>/dev/null)
        json_add_object ''
        json_add_int family "$family"
        json_add_string device "$device"
        json_add_string interface "$(printf '%s\n' "$info" | head -n 1)"
        json_add_string protocol "$(printf '%s\n' "$info" | tail -n 1)"
        json_add_boolean selected "$(if [ "$kind" = selected ]; then echo 1; else echo 0; fi)"
        json_add_string result "$result"
        json_add_int age "$((now - stamp))"
        json_close_object
    done < /tmp/routewolf-wan-status
fi
json_close_array
json_add_boolean dns_running "$(if /etc/init.d/dnsmasq running >/dev/null 2>&1; then echo 1; else echo 0; fi)"
json_add_string dns_probe "$(dns_probe)"
json_add_string https_ipv4 "$(https_probe 4 "$(printf '%s\n' "$uplinks4" | head -n 1)")"
json_add_string https_ipv6 "$(https_probe 6 "$(printf '%s\n' "$uplinks6" | head -n 1)")"
json_add_string tcp_probe not_tested
json_add_string udp_probe not_tested
json_add_string video_throughput not_tested
json_close_object
json_add_object tunnel
proto=$(get "$(get ui.active_profile).protocol")
case "$proto" in amneziawg|wireguard|openvpn|vless|singbox|outline) ;; *) proto=unknown ;; esac
json_add_string protocol "$proto"
dev=$(sed -n "s/^VPN_ROUTE_DEV='\([A-Za-z0-9_.-]*\)'$/\1/p" /etc/routewolf/route.conf 2>/dev/null | head -n 1)
case "$dev" in ''|*[!A-Za-z0-9_.-]*) dev= ;; esac
case "$proto" in
    vless|singbox|outline) [ -e /etc/routewolf-ui/native-active ] || dev=rwsub0 ;;
esac
up=0
if [ -n "$dev" ]; then
    flags=$(cat "/sys/class/net/$dev/flags" 2>/dev/null || echo 0)
    [ "$((flags & 1))" -eq 0 ] || up=1
fi
json_add_boolean link_up "$up"
json_add_boolean paused "$(if [ -e /etc/routewolf-ui/paused-route.conf ] || [ -e /etc/routewolf-ui/paused-singbox ]; then echo 1; else echo 0; fi)"
newest=0
case "$proto" in amneziawg) tool=awg ;; wireguard) tool=wg ;; *) tool= ;; esac
if [ -n "$tool" ] && [ -n "$dev" ]; then
    newest=$("$tool" show "$dev" latest-handshakes 2>/dev/null | awk '$2>t {t=$2} END {print t+0}')
fi
age=0
[ "$newest" -le 0 ] || age=$(($(date +%s)-newest))
[ "$age" -ge 0 ] || age=0
json_add_boolean handshake_seen "$(if [ "$newest" -gt 0 ]; then echo 1; else echo 0; fi)"
json_add_int handshake_age_seconds "$age"
json_close_object
json_add_array categories
library=1
[ "$(get ui.project_lists)" != 0 ] || library=0
for group in youtube telegram meta ai discord 4pda; do
    json_add_object ''
    json_add_string id "$group"
    configured=0
    for section in $(uci -q -X show routewolf_ui | sed -n 's/^routewolf_ui\.\([a-zA-Z0-9_]*\)=service$/\1/p'); do
        [ "$(get "$section.enabled")" = 1 ] && [ "$(get "$section.category")" = "$group" ] && [ "$(get "$section.target")" != main ] && configured=1
    done
    json_add_boolean explicit_rule "$configured"
    json_add_boolean library_selected "$library"
    for kind in domains ipv4; do
        file="/etc/routewolf/lists/$kind.lst"
        [ -s "$file" ] || file="/usr/share/routewolf/library/$kind.lst"
        count=0; updated=0
        if [ -s "$file" ]; then
            count=$(LC_ALL=C awk -v group="$group" -v offset=0 -v limit=0 -f "$lib/library.awk" "$file" | tail -n 1)
            updated=$(date -r "$file" +%s 2>/dev/null || echo 0)
        fi
        json_add_int "$kind" "$(number "$count")"
        json_add_int "${kind}_updated" "$(number "$updated")"
    done
    json_close_object
done
json_close_array
json_add_object service_routes
json_add_boolean enabled "$(if [ "$(get ui.services_enabled)" = 1 ]; then echo 1; else echo 0; fi)"
json_add_boolean policy_loaded "$(if nft list table inet routewolf_services >/dev/null 2>&1; then echo 1; else echo 0; fi)"
json_add_int applied "$(number "$(cat /etc/routewolf-ui/services/applied 2>/dev/null)")"
json_add_boolean ipv4_only 1
json_add_string health_basis recent_handshake
json_close_object
json_dump
