#!/bin/sh
# Replace project-owned executables in place and carry forward the list cache.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
archive="$here/../releases/runtime-v60-r104.tar.gz"
[ -f "$archive" ] || exit 1
stage=$(mktemp -d /tmp/routewolf-migrate.XXXXXX)
complete=no
installed=
cleanup() {
    if [ "$complete" != yes ]; then
        for file in $installed; do
            if [ -f "$stage/before/$file" ]; then
                cp -p "$stage/before/$file" "/$file"
            else
                rm -f "/$file"
            fi
        done
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
tar -xzf "$archive" -C "$stage"
# The archive is part of the verified project release. Validate every script
# before replacing any live file.
for dir in usr/sbin etc/init.d etc/hotplug.d/iface etc/hotplug.d/net; do
    for source in "$stage/$dir/"*; do
        [ -f "$source" ] && [ ! -L "$source" ] || exit 1
        sh -n "$source"
    done
done
for dir in usr/sbin etc/init.d etc/hotplug.d/iface etc/hotplug.d/net; do
    mkdir -p "/$dir"
    for source in "$stage/$dir/"*; do
        file="$dir/${source##*/}"
        cmp -s "$source" "/$file" && [ -x "/$file" ] && continue
        if [ -e "/$file" ]; then
            [ -f "/$file" ] || exit 1
            mkdir -p "$stage/before/$dir"
            cp -p "/$file" "$stage/before/$file"
        fi
        installed="$installed $file"
        cp "$source" "/$file.rw-new"
        chmod 755 "/$file.rw-new"
        mv -f "/$file.rw-new" "/$file"
    done
done
mkdir -p /etc/routewolf/lists
for pair in route.conf:domain-routing-route.conf user.conf:domain-routing-user.conf; do
    dest=${pair%%:*}; old=${pair#*:}
    if [ ! -f "/etc/routewolf/$dest" ] && [ -f "/etc/$old" ]; then
        cp -p "/etc/$old" "/etc/routewolf/$dest"
    fi
done
for kind in domains ipv4 ipv6; do
    dest="/etc/routewolf/lists/$kind.lst"
    [ ! -f "$dest" ] || continue
    for old in "/etc/domain-routing/lists/$kind.lst" "/tmp/dnsmasq.d/$kind.lst" "/tmp/lst/$kind.lst"; do
        if [ -f "$old" ]; then cp -p "$old" "$dest"; break; fi
    done
done
# Old installs can lack source configuration. Restore the standard full
# profile only when both current and legacy configuration are absent.
if [ ! -f /etc/routewolf/user.conf ]; then
    cat > /etc/routewolf/user.conf <<'CONFIG'
LIST_PROFILE='full'
DOMAINS_URL='https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/lists/domains-dnsmasq-nfset.lst'
IPV4_URL='https://raw.githubusercontent.com/dagmagnat/RouteWolf/main/lists/ipv4.lst'
IPV6_URL=''
IPV6_SUPPORT='0'
CONFIG
    chmod 600 /etc/routewolf/user.conf
    if [ ! -s /etc/routewolf/lists/domains.lst ]; then
        awk '/^[a-zA-Z0-9.-]+$/ {print "nftset=/" $0 "/4#inet#fw4#vpn_domains"}' "$here/../lists/domains-dnsmasq-nfset.lst" > /etc/routewolf/lists/domains.lst
    fi
    if [ ! -s /etc/routewolf/lists/ipv4.lst ]; then
        cp "$here/../lists/ipv4.lst" /etc/routewolf/lists/ipv4.lst
    fi
    touch /etc/routewolf/lists-restore-pending
fi
# Interrupted older refreshes left downloaded plain text in dnsmasq's
# configuration directory. Keep it for diagnosis outside the active conf-dir.
for name in domains.raw domains.lst.new; do
    if [ -f "/tmp/dnsmasq.d/$name" ]; then
        mkdir -p /tmp/routewolf-list-recovery
        mv "/tmp/dnsmasq.d/$name" "/tmp/routewolf-list-recovery/$name"
    fi
done
# Legacy names are replaced above with forwarding wrappers. Remove their
# duplicate scheduled executions after all replacement scripts are installed.
mkdir -p /etc/crontabs
touch /etc/crontabs/root
if [ -f /etc/crontabs/root ]; then
    awk '!/^[[:space:]]*#/ && /\/(getdomains|vpnroute|routewolf-awg-watchdog)([[:space:]]|$)/ {next} {print}' /etc/crontabs/root > "$stage/cron"
    # Upgrade only the old stock entry. Keep custom schedules.
    sed -i 's|^\*/30 \* \* \* \* /usr/sbin/routewolf-watchdog\.sh check >/dev/null 2>\&1$|*/15 * * * * /usr/sbin/routewolf-watchdog.sh check >/dev/null 2>\&1|' "$stage/cron"
    # LuCI-only installs may never have run the console watchdog setup.
    grep -Fq '/usr/sbin/routewolf-watchdog.sh check' "$stage/cron" ||
        echo '*/15 * * * * /usr/sbin/routewolf-watchdog.sh check >/dev/null 2>&1' >> "$stage/cron"
    grep -Fq '/usr/sbin/routewolf-watchdog.sh recover' "$stage/cron" ||
        echo '* * * * * [ -s /tmp/routewolf-tunnel-unhealthy ] && /usr/sbin/routewolf-watchdog.sh recover >/dev/null 2>&1' >> "$stage/cron"
    if ! cmp -s "$stage/cron" /etc/crontabs/root; then
        cat "$stage/cron" > /etc/crontabs/root
        /etc/init.d/cron restart
    fi
fi
if [ -x /etc/init.d/routewolf-awg-watchdog ]; then
    /etc/init.d/routewolf-awg-watchdog stop || :
    /etc/init.d/routewolf-awg-watchdog disable || :
    rm -f /etc/init.d/routewolf-awg-watchdog
fi
complete=yes
echo 'RouteWolf runtime migrated.'
