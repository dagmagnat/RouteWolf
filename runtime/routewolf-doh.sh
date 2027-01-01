#!/bin/sh
# Only manage the RouteWolf servers-file while the selected profile has no DNS.
set -eu
umask 077
dir=/tmp/dnsmasq.d
servers=$dir/.routewolf-profile-servers
conf=$dir/routewolf-profile-dns.conf
state=/etc/routewolf-ui
tag='# RouteWolf Google DoH'

eligible() {
    local id mode status device
    [ ! -e "$state/paused-route.conf" ] && [ ! -e "$state/paused-singbox" ] || return 1
    id=$(uci -q get routewolf_ui.ui.active_profile || :)
    mode=$(uci -q get routewolf_ui.ui.active_mode || :)
    status=$(cat /var/run/routewolf-ui-backup/status 2>/dev/null || :)
    case "$status" in
        checking|conflict|wan) return 1 ;;
        active)
            id=$(uci -q get routewolf_ui.ui.backup_profile) || return 1
            mode=$(uci -q get "routewolf_ui.$id.routing") || return 1 ;;
    esac
    case "$mode" in ''|routewolf) ;; *) return 1 ;; esac
    # Console installs can store DNS on the interface without a LuCI profile.
    device=$(sed -n "s/^VPN_ROUTE_DEV='\([a-zA-Z0-9_]*\)'$/\1/p" /etc/routewolf/route.conf 2>/dev/null | head -n1)
    if [ -z "$id" ] && [ -n "$device" ]; then
        [ -z "$(uci -q get "network.$device.dns" || :)" ] || return 1
    fi
    if [ -n "$id" ]; then
        [ -z "$(uci -q get "routewolf_ui.$id.dns" || :)" ] || return 1
    fi
}

render() {
    awk -F/ '
        /^nftset=\// && $2 ~ /^[A-Za-z0-9._-]+$/ {
            d=tolower($2)
            if ($3 ~ /#rwui_d4/) own[d]=1
            else if ($3 ~ /#rwui_e4/) exclude[d]=1
            else if ($3 !~ /#vpn_domains/) next
            names[d]=1
        }
        END {
            for (d in names)
                print "server=/" d "/" ((d in exclude && !(d in own)) ? "#" : "127.0.0.1#5054")
        }' | LC_ALL=C sort
}

ours() { grep -qxF "$tag" "$servers" 2>/dev/null; }
reload_dns() { ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null; }
clear_dns() {
    if ours; then
        : > "$servers"
        reload_dns
    fi
}

healthy() {
    pidof https-dns-proxy >/dev/null &&
        timeout 5 nslookup -type=A example.org 127.0.0.1:5054 2>/dev/null |
        grep -q '^Name:'
}

sync_dns() (
    if ! eligible || ! healthy; then clear_dns; exit 0; fi
    [ ! -s "$servers" ] || ours || exit 0
    tmp=$(mktemp "$dir/.rw-doh.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    set -- /dev/null
    for f in "$dir/domains.lst" "$dir/routewolf-ui.conf"; do
        [ ! -f "$f" ] || set -- "$@" "$f"
    done
    { echo "$tag"; cat "$@" | render; } > "$tmp"
    cmp -s "$tmp" "$servers" && exit 0
    dnsmasq --test -C "$tmp" >/dev/null 2>&1 || exit 1
    eligible || exit 0
    [ ! -s "$servers" ] || ours || exit 0
    chmod 644 "$tmp"
    mv -f "$tmp" "$servers"
    reload_dns
)

prepare() {
    mkdir -p "$dir"
    [ ! -L "$dir" ] || return 1
    set -- $(ls -nd "$dir")
    if [ "$1" = drwx------ ] && [ "$3" = 0 ] && [ "$4" = 0 ]; then
        chgrp dnsmasq "$dir" && chmod g+x "$dir" || return 1
    fi
    if [ ! -f "$servers" ]; then : > "$servers"; chmod 644 "$servers"; fi
    if [ ! -f "$conf" ]; then
        printf 'servers-file=%s\n' "$servers" > "$conf"
        chmod 644 "$conf"
        if ! dnsmasq --test -C "$conf" || ! /etc/init.d/dnsmasq restart; then
            rm -f "$conf"
            /etc/init.d/dnsmasq restart || :
            return 1
        fi
    fi
}

case "$1" in
    monitor)
        trap 'clear_dns; exit 0' TERM INT HUP
        while :; do
            sh "$0" sync || clear_dns
            sleep 30
        done ;;
    sync) sync_dns ;;
    eligible) ours && eligible ;;
    probe) healthy ;;
    prepare) prepare ;;
    stop) clear_dns ;;
    remove)
        clear_dns
        if [ ! -e "$state/profile-dns" ] && [ ! -s "$servers" ]; then
            rm -f "$conf" "$servers"
        fi ;;
    *) exit 2 ;;
esac
