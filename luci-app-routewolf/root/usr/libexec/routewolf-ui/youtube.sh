#!/bin/sh
# Read-only checks for selective routing on TV clients.
set -u
set -f
tv=${1:-}
if [ -n "$tv" ] && ! printf '%s\n' "$tv" | awk -F. '
    NF!=4 {exit 1}
    {for(i=1;i<=4;i++) if($i!~/^[0-9]+$/ || $i>255 || length($i)>3) exit 1}'; then
    echo 'Usage: routewolf-youtube.sh [TV_IPv4]' >&2
    exit 2
fi

answer_addresses() {
    awk '
        /^Name:/ {answer=1}
        answer && /^Address([[:space:]]+[0-9]+)?:/ {
            address=$NF
            sub(/#.*/, "", address)
            n=split(address, a, "."); valid=n==4
            for(i=1;i<=n;i++) if(a[i]!~/^[0-9]+$/ || a[i]>255) valid=0
            if(valid && !seen[address]++) print address
        }'
}

dns=$(uci -q get network.lan.ipaddr || :)
dns=${dns%/*}
device=$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@.l3_device')
case "$dns" in ''|*[!0-9.]*) dns=127.0.0.1 ;; esac
rules=$(ip -4 rule show 2>/dev/null)
mark=0x1
policy='list mark'
subscription_inactive=no
if printf '%s\n' "$rules" | grep -Eq '^92:.* fwmark 0x2000000/0x2000000 lookup 190[[:space:]]*$'; then
    if [ -n "$device" ] &&
        nft get element inet routewolf_subscription active_lans "{ \"$device\" }" >/dev/null 2>&1; then
        mark=0x02000000
        policy='subscription policy mark'
        if [ "$(cat /etc/routewolf-subscription/mode 2>/dev/null)" = routewolf ]; then
            mark=0x02000001
        fi
    else
        subscription_inactive=yes
    fi
fi
echo "RouteWolf YouTube diagnostic. Router DNS=$dns TV=${tv:-unspecified}"
echo 'Router DNS queries confirm router-side resolution. Client DNS and video transport require a client traffic check.'
echo 'An HTTP health check does not test QUIC/UDP playback or video throughput.'
echo 'Marked lookups simulate forwarding after classification.'
if [ "$subscription_inactive" = yes ]; then
    echo 'The subscription rule has no active routing lease for this LAN.'
fi
for host in www.youtube.com youtubei.googleapis.com i.ytimg.com yt3.ggpht.com redirector.googlevideo.com manifest.googlevideo.com; do
    addresses=$(nslookup "$host" "$dns" 2>/dev/null | answer_addresses)
    printf '\n%s\n' "$host"
    if [ -z "$addresses" ]; then echo 'No IPv4 answer. This alone does not prove video failure.'; continue; fi
    for address in $addresses; do
        printf '  %s; membership:' "$address"
        for set in vpn_domains vpn_subnets rwui_d4 rwui_i4 rwui_e4 rwui_x4; do
            if nft get element inet fw4 "$set" "{ $address }" >/dev/null 2>&1; then printf ' %s' "$set"; fi
        done
        echo
        if [ -n "$tv" ] && [ -n "$device" ]; then
            printf '  Client lookup with %s %s: ' "$policy" "$mark"
            ip -4 route get "$address" from "$tv" iif "$device" mark "$mark" 2>/dev/null || echo unavailable
        else
            printf '  Router lookup with %s %s: ' "$policy" "$mark"
            ip -4 route get "$address" mark "$mark" 2>/dev/null || echo unavailable
        fi
    done
done
echo
echo 'Active tunnel and subscription policies:'
if [ -r /etc/routewolf/route.conf ]; then
    grep -E "^VPN_ROUTE_(DEV|MTU)=" /etc/routewolf/route.conf
fi
for file in /var/run/routewolf-subscription/status /var/run/routewolf-ui-backup/status; do
    [ ! -r "$file" ] || { printf '%s: ' "$file"; cat "$file"; }
done
printf '%s\n' "$rules"
echo
echo 'DNS interception, IPv6 answer filtering, offloading:'
uci -q show firewall | grep -E "\.name='routewolf_force_dns'|\.(flow_offloading|flow_offloading_hw)=" || :
printf 'filter_aaaa='
uci -q get 'dhcp.@dnsmasq[0].filter_aaaa' || echo unset
echo
if [ -n "$tv" ]; then
    echo "During failed playback inspect TV DNS and UDP/TCP 443 for $tv."
    if command -v tcpdump >/dev/null 2>&1; then
        echo "tcpdump -ni ${device:-br-lan} 'host $tv and (port 53 or port 443)'"
    fi
fi
