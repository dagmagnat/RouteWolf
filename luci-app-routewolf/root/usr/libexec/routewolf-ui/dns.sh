#!/bin/sh
# Split DNS follows the current tunnel and the applied routing lists.
set -eu
set -f
umask 077
state=/etc/routewolf-ui
run=/var/run/routewolf-profile-dns
conf=/tmp/dnsmasq.d/routewolf-profile-dns.conf
servers=/tmp/dnsmasq.d/.routewolf-profile-servers

render() {
    local profile=$1 value address
    case "$profile" in ''|*[!a-zA-Z0-9_]*) return 0 ;; esac
    value=$(uci -q get "routewolf_ui.$profile.dns" || :)
    set -- $value
    [ "$#" -le 4 ] || return 1
    for address; do
        case "$address" in
            0.0.0.0|127.*|::|::1|*[!a-fA-F0-9.:]*) return 1 ;;
            *:*|*.*.*.*) printf 'server=%s\n' "$address" ;;
            *) return 1 ;;
        esac
    done
}

# Early list startup uses umask 077. SIGHUP reads servers-file after
# dnsmasq has dropped root. Grant traversal only, never listing or writes.
allow_reload() {
    local dir=$1 gid
    [ ! -L "$dir" ] || return 1
    set -- $(ls -nd "$dir")
    [ "$1" = drwx------ ] && [ "$3" = 0 ] || return 0
    gid=$(id -g dnsmasq 2>/dev/null) || return 1
    [ "$4" = 0 ] || [ "$4" = "$gid" ] || return 1
    chgrp "$gid" "$dir" && chmod g+x "$dir"
}

files() {
    mkdir -p /tmp/dnsmasq.d
    allow_reload /tmp/dnsmasq.d || return 1
    if [ ! -f "$servers" ]; then
        : > "$servers"
        chmod 644 "$servers"
    fi
    printf 'servers-file=%s\n' "$servers" > "$conf"
    chmod 644 "$conf"
}

prepare() (
    testfile=$(mktemp /tmp/routewolf-profile-dns.XXXXXX)
    trap 'rm -f "$testfile"' EXIT
    render "$1" > "$testfile" || return 1
    [ -s "$testfile" ] || return 0
    dnsmasq --test --conf-file="$testfile" >/dev/null 2>&1 || return 1
    [ ! -e "$state/profile-dns" ] || return 0
    [ "$(uci -q get 'dhcp.@dnsmasq[0].confdir' || :)" = /tmp/dnsmasq.d ] || return 1
    files
    if dnsmasq --test --conf-file=/dev/null --conf-dir=/tmp/dnsmasq.d >/dev/null 2>&1 &&
        /etc/init.d/dnsmasq restart; then
        for attempt in 1 2 3 4 5 6; do
            if /etc/init.d/dnsmasq running; then
                mkdir -p "$state"
                touch "$state/profile-dns"
                return 0
            fi
            sleep 1
        done
    fi
    rm -f "$conf" "$servers"
    /etc/init.d/dnsmasq restart >/dev/null 2>&1 || :
    return 1
)

lease_exists() {
    local lan
    lan=$(ubus call network.interface.lan status | jsonfilter -e '@.l3_device')
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    nft get element inet "$1" "${2:-active_lans}" "{ \"$lan\" }" >/dev/null 2>&1
}

# Use the applied nftset sources, never the download cache. A user entry
# overrides an exclusion, including when a parent domain matches.
domains_for_mode() {
    awk -F/ -v mode="$1" -v upstream="$2" '
    /^nftset=\// && $2 ~ /^[A-Za-z0-9._-]+$/ {
        d=tolower($2)
        if ($3 ~ /#rwui_d4/) own[d]=1
        else if ($3 ~ /#rwui_e4/) exclude[d]=1
        else if ($3 !~ /#vpn_domains/) next
        names[d]=1
    }
    END {
        count=split(upstream,addr," ")
        # /#/ shares the default resolver pool on dnsmasq 2.93. Match
        # DNS label endings instead, below every explicit domain rule.
        if (mode=="inverse" || mode=="full") {
            endings="abcdefghijklmnopqrstuvwxyz0123456789"
            for (j=1;j<=length(endings);j++)
                for (i=1;i<=count;i++)
                    print "server=/*" substr(endings,j,1) "/" addr[i]
        }
        if (mode=="full") exit
        for (d in names) {
            direct=(d in exclude && !(d in own))
            if (mode=="inverse") direct=!direct
            if (direct) print "server=/" d "/#"
            else for (i=1;i<=count;i++) print "server=/" d "/" addr[i]
        }
    }' | LC_ALL=C sort
}

reset_rules() {
    local family device lookup
    [ -f "$run/rules" ] || return 0
    while read -r family device lookup; do
        ip "$family" rule del priority 97 oif "$device" table "$lookup" >/dev/null 2>&1 || :
    done < "$run/rules"
    rm -f "$run/rules"
}

# Restrict routing to sockets explicitly bound to this tunnel. An ISP
# resolver with the very same IP must retain its normal route.
bound_route() {
    local family=$1 device=$2 lookup=$3 address=$4 current
    ip "$family" route show table "$lookup" default dev "$device" 2>/dev/null |
        grep -q '^default' || return 1
    if ! ip "$family" route get "$address" oif "$device" 2>/dev/null |
            grep -Fq " dev $device "; then
        current=$(ip "$family" rule show | awk '$1=="97:"')
        [ -z "$current" ] || return 1
        ip "$family" rule add priority 97 oif "$device" table "$lookup" || return 1
        printf '%s %s %s\n' "$family" "$device" "$lookup" >> "$run/rules"
    fi
    ip "$family" route get "$address" oif "$device" 2>/dev/null |
        grep -Fq " dev $device "
}

# Test the actual upstream without changing LAN DNS or querying a cached
# record. The isolated resolver has no system upstream and no DHCP socket.
probe_dns() (
    local arg pid name
    set -- $1
    [ "$#" -gt 0 ] || return 1
    for arg do
        shift
        set -- "$@" "--server=$arg"
    done
    dnsmasq -k -C /dev/null --no-resolv --no-hosts --cache-size=0 \
        --bind-interfaces --listen-address=127.0.0.1 --port=49553 \
        --pid-file="$run/probe.pid" "$@" >/dev/null 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :' EXIT
    trap 'exit 1' INT TERM HUP
    sleep 1
    for name in example.org example.net; do
        kill -0 "$pid" 2>/dev/null || return 1
        if timeout 3 nslookup "$name" 127.0.0.1:49553 2>/dev/null | grep -q '^Name:'; then
            return 0
        fi
    done
    return 1
)

publish() {
    local candidate=$1
    cmp -s "$candidate" "$servers" && return 0
    chmod 644 "$candidate" && mv -f "$candidate" "$servers" || return 1
    ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1 ||
        { rm -f "$run/key"; return 1; }
}

reset_dns() {
    rm -f "$run/key" "$run/checked"
    if [ -s "$servers" ]; then
        : > "$servers"
        ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1 || :
    fi
    reset_rules
}

select_path() {
    local status
    [ ! -e "$state/paused-route.conf" ] && [ ! -e "$state/paused-singbox" ] || return 1
    status=$(cat /var/run/routewolf-ui-backup/status 2>/dev/null || :)
    profile=$(uci -q get routewolf_ui.ui.active_profile || :)
    mode=$(uci -q get routewolf_ui.ui.active_mode || :)
    case "$status" in
        active)
            lease_exists routewolf_ui_backup || return 1
            profile=$(uci -q get routewolf_ui.ui.backup_profile || :)
            device=$(uci -q get routewolf_ui.ui.backup_device || :)
            case "$device" in
                rwsubb0) mode=$(cat "$state/backup-proxy/mode") || return 1 ;;
                awgrwb|wgrwb|tunrwb) mode=$(uci -q get "network.$device.routewolf_backup_mode") || return 1 ;;
                *) return 1 ;;
            esac
            lookup=197 ;;
        checking|wan|conflict) return 1 ;;
        *)
            device=$(sed -n "s/^VPN_ROUTE_DEV='\([a-zA-Z0-9_]*\)'$/\1/p" /etc/routewolf/route.conf 2>/dev/null | head -n1)
            if [ -n "$device" ]; then
                lease_exists routewolf_ui_backup primary_lans || return 1
                lookup=99
            else
                [ ! -e "$state/native-active" ] && lease_exists routewolf_subscription || return 1
                device=rwsub0
                lookup=190
            fi ;;
    esac
    case "$profile" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
    case "$mode" in routewolf|inverse|full) ;; *) return 1 ;; esac
}

sync_servers() (
    if [ -x /etc/routewolf/doh.sh ] && /etc/routewolf/doh.sh eligible; then return 0; fi
    [ -f "$servers" ] || return 0
    mkdir -p "$run"
    cut -d. -f1 /proc/uptime > "$run/heartbeat"
    select_path || { reset_dns; return 0; }
    addresses=$(uci -q get "routewolf_ui.$profile.dns" || :)
    set -- $addresses
    [ "$#" -gt 0 ] && [ "$#" -le 4 ] || { reset_dns; return 0; }
    path="$profile $mode $device $lookup $addresses"
    if [ "$(cat "$run/path" 2>/dev/null || :)" != "$path" ]; then
        reset_dns
        echo "$path" > "$run/path"
    fi
    upstream=
    for address do
        case "$address" in
            0.0.0.0|127.*|::|::1|*[!a-fA-F0-9.:]*) continue ;;
            *:*) family=-6 ;;
            *.*.*.*) family=-4 ;;
            *) continue ;;
        esac
        bound_route "$family" "$device" "$lookup" "$address" || continue
        upstream="$upstream $address@$device"
    done
    [ -n "$upstream" ] || { reset_dns; return 0; }
    now=$(cut -d. -f1 /proc/uptime)
    checked=$(cat "$run/checked" 2>/dev/null || echo 0)
    if [ "$checked" -le "$now" ] || [ "$(cat "$run/probed" 2>/dev/null || :)" != "$upstream" ]; then
        if ! probe_dns "$upstream"; then
            reset_dns
            echo "$upstream" > "$run/probed"
            echo $((now+20)) > "$run/checked"
            rm -f "$run/ready"
            return 0
        fi
        echo "$upstream" > "$run/probed"
        touch "$run/ready"
        echo $((now+60)) > "$run/checked"
    fi
    [ -e "$run/ready" ] || return 0
    # The tunnel can have changed during a slow upstream probe.
    select_path && [ "$path" = "$profile $mode $device $lookup $addresses" ] ||
        { reset_dns; return 0; }
    set -- /dev/null
    for file in /tmp/dnsmasq.d/domains.lst /tmp/dnsmasq.d/routewolf-ui.conf; do
        [ ! -f "$file" ] || set -- "$@" "$file"
    done
    key="$path $upstream $(cat "$@" | md5sum)"
    [ "$(cat "$run/key" 2>/dev/null || :)" != "$key" ] || return 0
    tmp=$(mktemp /tmp/dnsmasq.d/.routewolf-servers.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    cat "$@" | domains_for_mode "$mode" "$upstream" > "$tmp"
    dnsmasq --test --conf-file="$tmp" >/dev/null 2>&1 || { reset_dns; return 1; }
    allow_reload /tmp/dnsmasq.d || return 1
    publish "$tmp" && echo "$key" > "$run/key"
)
remove_configuration() {
    reset_dns
    [ ! -e "$state/profile-dns" ] || rm -f "$state/profile-dns"
    if [ -f "$servers" ]; then
        : > "$servers"
        ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1 || :
    fi
    rm -f "$conf"
}

case "${1:-}" in
    prepare) prepare "$2" ;;
    boot) [ ! -e "$state/profile-dns" ] || files ;;
    guard)
        while sleep 12; do
            [ -s "$servers" ] || continue
            if [ -x /etc/routewolf/doh.sh ] && /etc/routewolf/doh.sh eligible; then continue; fi
            last=$(cat "$run/heartbeat" 2>/dev/null || echo 0)
            now=$(cut -d. -f1 /proc/uptime)
            if [ "$((now-last))" -gt 36 ] || ! select_path; then reset_dns; fi
        done ;;
    reset) reset_dns ;;
    sync) sync_servers ;;
    remove) remove_configuration ;;
    *) exit 2 ;;
esac
