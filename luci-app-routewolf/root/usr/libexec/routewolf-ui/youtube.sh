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

# Use the first (original) tuple for the client and service, and the reply
# destination for the source address selected by masquerade on this connection.
tv_connections() {
    awk -v tv="$1" '
        $1=="ipv4" && ($3=="udp" || $3=="tcp") {
            src=""; dst=""; port=""; reply=""; ndst=0
            for(i=1;i<=NF;i++) {
                if($i~/^src=/ && src=="") src=substr($i,5)
                if($i~/^dst=/) {
                    ndst++
                    if(ndst==1) dst=substr($i,5)
                    if(ndst==2) reply=substr($i,5)
                }
                if($i~/^dport=/ && port=="") port=substr($i,7)
            }
            if(src!=tv || port!="443" || reply=="") next
            if(!seen[$3,dst,reply]++) {
                print $3, dst, reply
                if(++count>=16) exit
            }
        }' "$2"
}

show_tv_connections() {
    local table=/proc/net/nf_conntrack dev addrs connections proto dest reply result set
    [ -r "$table" ] || { echo 'IPv4 connection tracking snapshot unavailable.'; return; }
    dev=$(sed -n "s/^VPN_ROUTE_DEV='\\([A-Za-z0-9_.-]*\\)'$/\\1/p" /etc/routewolf/route.conf 2>/dev/null)
    addrs=
    if [ -n "$dev" ]; then
        addrs=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{split($4,a,"/"); print a[1]}')
    fi
    connections=$(tv_connections "$tv" "$table")
    echo 'TV IPv4 TCP/UDP 443 connections before DNS probes (up to 16, any service):'
    [ -n "$connections" ] || { echo 'No matching IPv4 connections in this snapshot.'; return; }
    printf '%s\n' "$connections" | while read -r proto dest reply; do
        result='egress unconfirmed'
        if [ -n "$addrs" ] && printf '%s\n' "$addrs" | grep -Fxq "$reply"; then
            result="SNAT matches $dev"
        fi
        printf '  %s dst=%s reply-dst=%s (%s)' "$proto" "$dest" "$reply" "$result"
        for set in vpn_domains vpn_subnets; do
            if nft get element inet fw4 "$set" "{ $dest }" >/dev/null 2>&1; then printf ' %s' "$set"; fi
        done
        echo
    done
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
[ -z "$tv" ] || show_tv_connections
awk '/^MemAvailable:/ {print "Available RAM: " $2 " KiB"}' /proc/meminfo 2>/dev/null || :
if [ -r /proc/sys/net/netfilter/nf_conntrack_count ] && [ -r /proc/sys/net/netfilter/nf_conntrack_max ]; then
    printf 'Tracked connections: %s / %s\n' "$(cat /proc/sys/net/netfilter/nf_conntrack_count)" "$(cat /proc/sys/net/netfilter/nf_conntrack_max)"
fi
# DNS host sets can outlive individual CDN DNS replies. Count entries without
# retaining or printing the address list, so snapshots can be compared by uptime.
printf 'Uptime seconds: '; cut -d. -f1 /proc/uptime 2>/dev/null || :
nft -n list set inet fw4 vpn_domains 2>/dev/null | awk '
    /set vpn_domains[[:space:]]*\{/ {found=1}
    /elements[[:space:]]*=/ {active=1; sub(/^.*elements[[:space:]]*=[[:space:]]*\{/, "")}
    active {
        last=index($0,"}"); if(last) $0=substr($0,1,last-1)
        n=split($0,items,","); for(i=1;i<=n;i++) if(items[i] ~ /[0-9]/) count++
        if(last) active=0
    }
    END {if(found) print "vpn_domains IPv4 entries:", count+0}'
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
