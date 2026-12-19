#!/bin/sh
# Run inside a disposable OpenWrt rootfs with an isolated network namespace.
set -eu
[ -f /.dockerenv ] || exit 2
. /etc/openwrt_release
echo "Testing OpenWrt $DISTRIB_RELEASE"
case "$DISTRIB_RELEASE" in
    23.05.*|24.10.*) command -v opkg ;;
    25.12.*) command -v apk ;;
    *) exit 2 ;;
esac

scratch=/tmp/routewolf-compat
mkdir -p "$scratch" /var/run/ubus /tmp/resolv.conf.d
trap 'rc=$?; if [ "$rc" -ne 0 ]; then cat "$scratch/netifd.log" 2>/dev/null || :; ip -4 route show || :; ip -6 route show || :; fi' EXIT
archive=$(sed -n 's/^luci_archive=//p' /work/releases/luci-current.manifest)
tar -xzf "/work/releases/$archive" -C "$scratch"
sh -n "$scratch/routewolf-install.sh"
runtime=$(find "$scratch/releases" -name 'runtime-*.tar.gz' -print)
tar -xzf "$runtime" -C /
watchdog=/usr/sbin/routewolf-watchdog.sh
for script in "$watchdog" /etc/hotplug.d/iface/30-routewolf-route /usr/sbin/rw; do sh -n "$script"; done
sed '/^case "\$1" in$/,$d' "$watchdog" > "$scratch/watchdog-functions.sh"
. "$scratch/watchdog-functions.sh"

for dev in pppoe-fiber wwan-test awgtest; do
    ip link add dev "$dev" type dummy
    ip link set dev "$dev" up
done
ip link set lo up
cat > /etc/config/network <<'CONFIG'
config interface 'provider_fiber'
    option device 'pppoe-fiber'
    option proto 'static'
    option ipaddr '192.0.2.2/24'
    option gateway '192.0.2.1'
    option metric '10'

config interface 'provider_modem'
    option device 'wwan-test'
    option proto 'static'
    option ipaddr '198.51.100.2/24'
    option gateway '198.51.100.1'
    option metric '20'
CONFIG
ubusd &
for i in 1 2 3 4 5; do ubus list >/dev/null 2>&1 && break; sleep 1; done
netifd -h /bin/true -S > "$scratch/netifd.log" 2>&1 &
for i in 1 2 3 4 5; do wan_event provider_fiber && wan_event provider_modem && break; sleep 1; done
wan_event provider_fiber
wan_event provider_modem
[ "$("$watchdog" uplinks 4 | head -n 1)" = pppoe-fiber ]
remember_uplinks
ubus call network.interface.provider_fiber down >/dev/null
for i in 1 2 3 4 5; do uplink_changed && break; sleep 1; done
uplink_changed
[ "$("$watchdog" uplinks 4)" = wwan-test ]
ubus call network.interface.provider_modem down >/dev/null
for i in 1 2 3 4 5; do ! "$watchdog" uplink-ready && break; sleep 1; done
if "$watchdog" uplink-ready; then echo 'Both uplinks are down' >&2; exit 1; fi

# A point-to-point-style route has no `via`. RouteWolf's own tunnel may not
# count as an uplink even if a stale default ended up in the main table.
killall netifd
for i in 1 2 3 4 5; do ! pidof netifd >/dev/null && break; sleep 1; done
ip link set dev pppoe-fiber up
ip link set dev wwan-test up
ip -4 route add default dev pppoe-fiber
ip -6 route add default dev wwan-test
mkdir -p /etc/routewolf
printf "VPN_ROUTE_DEV='awgtest'\n" > /etc/routewolf/route.conf
ip -4 route add default dev awgtest metric 99
[ "$("$watchdog" uplinks 4)" = pppoe-fiber ]
[ "$("$watchdog" uplinks 6)" = wwan-test ]
ip -4 route del default dev pppoe-fiber
"$watchdog" uplink-ready

# An independent OpenVPN def1 exit is valid only with both halves.
ip -4 route add 0.0.0.0/1 dev wwan-test
[ -z "$("$watchdog" uplinks 4)" ]
ip -4 route add 128.0.0.0/1 dev wwan-test
[ "$("$watchdog" uplinks 4)" = wwan-test ]
ip -4 route del 0.0.0.0/1 dev wwan-test
ip -4 route del 128.0.0.0/1 dev wwan-test

# Use the firmware's dnsmasq and BusyBox nslookup without extra packages.
dnsmasq --keep-in-foreground --conf-file=/dev/null --no-resolv --bind-interfaces \
    --listen-address=127.0.0.1 --address=/openwrt.org/192.0.2.42 &
sleep 1
nslookup -type=A -timeout=4 -retry=1 openwrt.org 127.0.0.1
report=$(sh "$scratch/luci-app-routewolf/root/usr/libexec/routewolf-ui/diagnostics.sh")
[ "$(printf '%s\n' "$report" | jsonfilter -e '@.connectivity.dns_probe')" = ok ]
[ "$(printf '%s\n' "$report" | jsonfilter -e '@.connectivity.ipv6_devices[0]')" = wwan-test ]
[ "$(printf '%s\n' "$report" | jsonfilter -e '@.connectivity.https_ipv4')" = no_route ]
echo 'OpenWrt userspace compatibility checks passed.'
