#!/bin/sh
set -e
umask 077
lib=/usr/libexec/routewolf-ui
state=/etc/routewolf-ui
route=/etc/routewolf/route.conf
watchdog=/etc/routewolf/watchdog.conf
. "$lib/dependencies.sh"

fail() { printf '%s\n' "$*" >&2; exit 1; }
key_ok() { printf '%s\n' "$1" | grep -Eq '^[A-Za-z0-9+/]{43}=$'; }

render_inverse_rules() {
    local lan=$1 ipv6_rule=
    # Keep membership in bit 27 for the reserve policy after inverting bit 0.
    if [ "$2" = 1 ]; then
        ipv6_rule='ip6 daddr 2000::/3 meta mark set meta mark | 1'
    fi
    cat <<EOF
chain rwui_full {
    type filter hook prerouting priority -148; policy accept;
    iifname != "$lan" return
    meta mark & 1 != 0 meta mark set (meta mark & 0xfffffffe) | 0x08000000 return
    fib daddr type local return
    fib daddr oifname "$lan" return
    ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 } return
    meta nfproto ipv4 meta mark set meta mark | 1
    $ipv6_rule
}
EOF
}

configure_full_routing() {
    local routing=$1 lan=$2 use6
    if [ "$routing" = inverse ]; then
        use6=$(sed -n "s/^IPV6_SUPPORT='\([01]\)'$/\1/p" /etc/routewolf/user.conf | head -n 1)
        render_inverse_rules "$lan" "${use6:-0}" > "$state/full.nft"
    elif [ "$routing" = full ]; then
        cat > "$state/full.nft" <<EOF
chain rwui_full {
    type filter hook prerouting priority -148; policy accept;
    iifname "$lan" fib daddr type local return
    iifname "$lan" ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 } return
    iifname "$lan" meta nfproto ipv4 meta mark set meta mark | 1
}
EOF
    fi
    if [ "$routing" = full ] || [ "$routing" = inverse ]; then
        uci set firewall.routewolf_ui_full=include
        uci set firewall.routewolf_ui_full.type=nftables
        uci set firewall.routewolf_ui_full.position=table-post
        uci set "firewall.routewolf_ui_full.path=$state/full.nft"
    else
        uci -q delete firewall.routewolf_ui_full || :
    fi
}

device_up() {
    local flags
    flags=$(cat "/sys/class/net/$1/flags" 2>/dev/null) || return 1
    [ "$((flags & 1))" -ne 0 ]
}

managed_wireguard_slot() {
    case "$1" in awgui0|awgui1|wgui0|wgui1|awgrwb|wgrwb) ;; *) return 1 ;; esac
    [ "$(uci -q get "network.$1.routewolf_ui" || :)" = 1 ]
}

retire_wireguard_slot() {
    managed_wireguard_slot "$1" || return 0
    [ -z "$(uci changes network)" ] || return 1
    ifdown "$1" || return 1
    uci set "network.$1.auto=0" && uci commit network
}

prune_wireguard_slots() (
    for package in network firewall; do [ -z "$(uci changes "$package")" ] || return 0; done
    keep=$(sed -n "s/^VPN_ROUTE_DEV='\([A-Za-z0-9_]*\)'$/\1/p" "$route" "$state/paused-route.conf" 2>/dev/null || :)
    keep="$keep $(uci -q get routewolf_ui.ui.backup_device || :)"
    keep="$keep $(cat /var/run/routewolf-ui-backup/device 2>/dev/null || :)"
    keep="$keep $(sed -n "s/^WATCHDOG_UCI_IFACE='\([A-Za-z0-9_]*\)'$/\1/p" "$watchdog" "$state/paused-watchdog.conf" 2>/dev/null || :)"
    slots=
    for dev in awgui0 awgui1 wgui0 wgui1 awgrwb wgrwb; do
        managed_wireguard_slot "$dev" || continue
        printf '%s\n' $keep | grep -Fxq "$dev" && continue
        [ "$(uci -q get "network.$dev.auto" || :)" = 0 ] || continue
        [ ! -e "/sys/class/net/$dev" ] || continue
        status=$(ubus call "network.interface.$dev" status 2>/dev/null) || continue
        [ "$(printf '%s' "$status" | jsonfilter -e '@.up' -e '@.pending')" = "$(printf 'false\nfalse')" ] || continue
        zone="routewolf_ui_$dev"
        # Skip slots referenced by other firewall sections or network devices.
        if uci -q show firewall | awk -F= -v dev="$dev" -v zone="firewall.$zone" '
            $1 !~ ("^" zone "[.]") && $1 !~ ("^" zone "_lan[.]") &&
            $1 ~ /[.](network|device|src|dest)$/ {
                for (i=1; i<=split($2, values, " "); i++) if (values[i]=="\047" dev "\047") found=1
            }
            END {exit !found}'; then continue; fi
        if uci -q show network | awk -F= -v value="'$dev'" '
            $1 ~ /[.](device|interface|tunlink)$/ && $2 == value {found=1}
            END {exit !found}'; then continue; fi
        slots="$slots $dev"
    done
    [ -n "$slots" ] || return 0
    stage=$(mktemp -d /tmp/routewolf-ui-prune.XXXXXX)
    trap 'rm -rf "$stage"' EXIT
    cp /etc/config/network /etc/config/firewall "$stage/"
    apply_prune() {
        for dev in $slots; do
            zone="routewolf_ui_$dev"
            uci -q delete "network.$dev" || return 1
            uci -q delete "network.$zone" || :
            uci -q delete "firewall.$zone" || :
            uci -q delete "firewall.${zone}_lan" || :
        done
        fw4 check && uci commit network && uci commit firewall &&
            ubus call network reload >/dev/null && fw4 reload
    }
    if ! apply_prune; then
        for package in network firewall; do
            uci -q revert "$package" || :
            cp "$stage/$package" "/etc/config/$package"
        done
        ubus call network reload >/dev/null || :
        fw4 reload || :
        return 1
    fi
)

stop_old_wireguard_slots() {
    local previous attempt
    for previous in awgui0 awgui1 wgui0 wgui1; do
        [ "$previous" != "$dev" ] || continue
        [ "$(uci -q get "network.$previous.routewolf_ui" || :)" = 1 ] || continue
        uci set "network.$previous.auto=0" || return 1
        if [ "$previous" = "$active" ] && device_up "$previous"; then
            resume_previous=yes
        fi
        ifdown "$previous" >/dev/null 2>&1 || :
        for attempt in 1 2 3 4 5; do
            device_up "$previous" || break
            sleep 1
        done
        if device_up "$previous"; then return 1; fi
    done
}

native_profile() (
    profile=$1
    backup=${2:-no}
    service=no
    if [ "$backup" = service ]; then service=yes; backup=yes; fi
    reason invalid-profile
    case "$profile" in ''|*[!a-zA-Z0-9_]*) fail 'Invalid profile ID.' ;; esac
    [ "$(uci -q get "routewolf_ui.$profile")" = profile ] || fail 'Profile not found.'
    if [ ! -x /usr/sbin/routewolf-route.sh ]; then
        reason runtime-missing
        fail 'RouteWolf routing helper is missing.'
    fi
    for package in network firewall; do
        [ -z "$(uci changes "$package")" ] || fail 'Save or revert pending network and firewall changes first.'
    done

    protocol=$(uci -q get "routewolf_ui.$profile.protocol")
    routing=$(uci -q get "routewolf_ui.$profile.routing")
    launch=$(uci -q get "routewolf_ui.$profile.launch" || echo boot)
    case "$protocol" in wireguard) tool=wg ;; amneziawg) tool=awg ;; openvpn) tool=openvpn ;; *) fail 'This profile type cannot be activated by the trial.' ;; esac
    case "$routing" in routewolf|inverse|full) ;; *) fail 'Invalid routing mode.' ;; esac
    case "$launch" in boot) auto=1 ;; manual) auto=0 ;; *) fail 'Invalid launch mode.' ;; esac
    if [ "$backup" = yes ]; then
        auto=0
    fi

    temp=$(mktemp -d /tmp/routewolf-ui-vpn.XXXXXX)
    token_dir="$temp"
    changed=no
    ovpn_changed=no
    stopped_singbox=no
    resume_previous=no
    done_ok=no
    cleanup() {
        if [ "$changed" = yes ] && [ "$done_ok" != yes ]; then
            if [ "$ovpn_changed" = yes ]; then
                ubus call service delete "$(printf '{"name":"openvpn","instance":"%s"}' "$peer")" >/dev/null 2>&1 || :
                uci -q revert openvpn || :
                cp "$token_dir/openvpn" /etc/config/openvpn
                if [ -e "$token_dir/old.ovpn" ]; then
                    cp "$token_dir/old.ovpn" "$ovpn_file"
                else
                    rm -f "$ovpn_file"
                fi
            fi
            ifdown "$dev" >/dev/null 2>&1 || :
            for c in network firewall; do
                uci -q revert "$c" || :
                cp "$token_dir/$c" "/etc/config/$c"
            done
            if [ "$backup" != yes ]; then
                for file in "$route" "$watchdog" "$state/full.nft"; do
                    name=${file##*/}
                    if [ -e "$token_dir/$name" ]; then cp "$token_dir/$name" "$file"; else rm -f "$file"; fi
                done
            fi
            ubus call network reload >/dev/null 2>&1 || :
            if [ "$resume_previous" = yes ]; then ifup "$active" >/dev/null 2>&1 || :; fi
            fw4 reload >/dev/null 2>&1 || :
            [ "$backup" = yes ] || /usr/sbin/routewolf-route.sh >/dev/null 2>&1 || :
            if [ "$stopped_singbox" = yes ]; then
                /etc/init.d/routewolf-subscription-engine start >/dev/null 2>&1 || :
                /etc/init.d/routewolf-subscription start >/dev/null 2>&1 || :
            fi
        fi
        rm -rf "$token_dir"
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    uci -q get "routewolf_ui.$profile.config" > "$token_dir/profile"
    bytes=$(wc -c < "$token_dir/profile")
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 65536 ] || fail 'Profile is empty or too large.'
    set -- --luci-profile
    . "$lib/installer-functions.sh"
    phase config
    if [ "$tool" = openvpn ]; then
        [ -z "$(uci changes openvpn)" ] || fail 'Save or revert pending OpenVPN changes first.'
        phase config
        reason config-invalid
        LC_ALL=C awk -f "$lib/openvpn.awk" "$token_dir/profile" > "$token_dir/client.ovpn" ||
            fail 'Use a client profile with inline certificates and no scripts.'
        if [ -n "$(missing_components "$protocol")" ]; then
            prepare_package_index "$protocol"
            pkg_install openvpn-openssl kmod-tun
        fi
        [ -z "$(missing_components "$protocol")" ] || return 1
        mtu=
    else
        [ "$(grep -Eic '^[[:space:]]*\[Peer\][[:space:]]*$' "$token_dir/profile")" -eq 1 ] ||
            fail 'A single peer is required.'
        if grep -Eiq '^[[:space:]]*(PreUp|PostUp|PreDown|PostDown|Table)[[:space:]]*=' "$token_dir/profile"; then
            fail 'Custom hooks and route tables are unsupported.'
        fi

        # Reuse RouteWolf's profile parser and kernel/package compatibility tests.
        parse_awg_config_file "$token_dir/profile"
        private=$AWG_PRIVATE_KEY
        public=$AWG_PUBLIC_KEY
        psk=$AWG_PRESHARED_KEY
        [ -n "$AWG_IP" ] && key_ok "$private" && key_ok "$public" || fail 'Invalid keys or missing address.'
        [ -z "$psk" ] || key_ok "$psk" || fail 'Invalid preshared key.'
        [ "${AWG_ALLOWED_IPS:-0.0.0.0/0}" = 0.0.0.0/0 ] || fail 'The trial needs IPv4 AllowedIPs 0.0.0.0/0.'
        printf '%s\n' "$AWG_IP" | awk -F'[./]' '
            NF==5 && $5~/^[0-9]+$/ && $5>=1 && $5<=32 {
                for(i=1;i<5;i++) if($i!~/^[0-9]+$/ || $i>255) exit 1; ok=1
            } END { if(!ok) exit 1 }' || fail 'Set one IPv4 address with a prefix.'
        case "$AWG_ENDPOINT" in ''|*[!A-Za-z0-9.-]*) fail 'Set an IPv4 address or a hostname for Endpoint.' ;; esac
        port=${AWG_ENDPOINT_PORT:-51820}
        keepalive=${AWG_KEEPALIVE:-25}
        for number in "$port" "$keepalive"; do
            case "$number" in ''|*[!0-9]*) fail 'Invalid endpoint port or keepalive.' ;; esac
            [ "${#number}" -le 5 ] && [ "$number" -le 65535 ] || fail 'Port or keepalive is out of range.'
        done
        [ "$port" -ge 1 ] || fail 'Port must be greater than zero.'
        mtu=$(routewolf_mtu_or_default "$AWG_MTU" 1280)
        if [ "$tool" = awg ]; then
            awg_ensure_legacy_command || :
            AWG_PROFILE_MODE=auto
            awg_resolve_profile_version
            capability=$(awg_installed_generation || :)
            if ! awg_generation_supports "$capability" "$AWG_PROFILE_VERSION"; then
                release=$(ubus call system board | jsonfilter -e '@.release.version')
                if ! awg_can_install_profile "$AWG_PROFILE_VERSION" "$capability" "$release"; then
                    reason awg-profile-too-new
                    fail 'This OpenWrt release has no compatible build in the configured AWG package sources.'
                fi
                prepare_package_index "$protocol"
                phase packages
                reason package-install
                install_awg_packages
                reason awg-version
                capability=$(awg_installed_generation || :)
                awg_generation_supports "$capability" "$AWG_PROFILE_VERSION" ||
                    fail 'Installed AmneziaWG cannot support this profile version.'
            fi
        elif [ -n "$(missing_components "$protocol")" ]; then
            prepare_package_index "$protocol"
            pkg_install wireguard-tools kmod-wireguard
        fi
        [ -z "$(missing_components "$protocol")" ] || return 1
    fi
    if ! load_network_protocol "$protocol"; then
        fail 'OpenWrt has not loaded the installed tunnel protocol after restarting the network.'
    fi
    phase start
    reason tunnel-start

    active=$(sed -n "s/^VPN_ROUTE_DEV='\([a-zA-Z0-9_.-]*\)'$/\1/p" "$route" 2>/dev/null | head -n1)
    case "$backup:$tool" in
        yes:openvpn) dev=tunrwb ;;
        yes:*) dev="${tool}rwb" ;;
        no:openvpn) dev=tunrw0; [ "$active" != "$dev" ] || dev=tunrw1 ;;
        *) dev="${tool}ui0"; [ "$active" != "$dev" ] || dev="${tool}ui1" ;;
    esac
    if [ "$service" = yes ]; then
        case "$tool" in awg|wg) ;; *) fail 'Additional service tunnels currently require AmneziaWG or WireGuard.' ;; esac
        [ -z "$(uci -q get "routewolf_ui.$profile.existing_ref" || :)" ] || fail 'Use an independently saved client configuration.'
        prefix=wgs; [ "$tool" != awg ] || prefix=aws
        dev="$prefix$(printf '%s' "$profile" | sha256sum | cut -c1-8)"
        if uci -q get "network.$dev" >/dev/null 2>&1 &&
           [ "$(uci -q get "network.$dev.routewolf_profile" || :)" != "$profile" ]; then
            fail 'The service interface name is already assigned to another profile.'
        fi
        for existing in $(uci -q -X show network | sed -n 's/^network\.\([a-zA-Z0-9_]*\)=interface$/\1/p'); do
            [ "$existing" = "$dev" ] && continue
            if [ "$(uci -q get "network.$existing.private_key" || :)" = "$private" ]; then
                fail 'Service tunnels require a separate client key to avoid peer roaming.'
            fi
        done
    fi
    if [ "$service" != yes ] && [ "$tool" != openvpn ]; then
        for existing in $(uci -q -X show network | sed -n 's/^network\.\([a-zA-Z0-9_]*\)=interface$/\1/p'); do
            [ "$(uci -q get "network.$existing.routewolf_ui_service" || :)" = 1 ] || continue
            if [ "$(uci -q get "network.$existing.private_key" || :)" = "$private" ]; then
                reason service-profile-in-use
                fail 'This client key is assigned to a service tunnel. Use a separate client key.'
            fi
        done
    fi
    peer="routewolf_ui_$dev"
    zone="routewolf_ui_$dev"
    forwarding="${zone}_lan"
    if uci -q get "network.$dev" >/dev/null &&
       { [ "$(uci -q get "network.$dev.routewolf_ui" || :)" != 1 ] ||
         { [ "$backup" = yes ] && [ "$(uci -q get "network.$dev.routewolf_ui_backup" || :)" != 1 ]; }; }; then
        fail 'The candidate interface name is already in use.'
    fi

    reason network-not-ready
    main=$(ip -4 route show table main default)
    /usr/sbin/routewolf-watchdog.sh uplink-ready || fail 'No usable internet default route.'
    lan=$(ubus call network.interface.lan status | jsonfilter -e '@.l3_device')
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) fail 'LAN device unavailable.' ;; esac
    reason tunnel-start
    mkdir -p "$state" /etc/routewolf
    for c in network firewall; do cp "/etc/config/$c" "$token_dir/$c"; done
    for file in "$route" "$watchdog" "$state/full.nft"; do
        if [ -e "$file" ]; then cp "$file" "$token_dir/${file##*/}"; fi
    done
    changed=yes
    if [ "$backup" != yes ]; then
        stop_old_wireguard_slots || fail 'The previous WireGuard interface is still up.'
    fi
    ifdown "$dev" >/dev/null 2>&1 || :
    uci -q delete "network.$dev" || :
    uci -q delete "network.$peer" || :
    uci set "network.$dev=interface"
    uci set "network.$dev.routewolf_profile=$profile"
    if [ "$tool" = openvpn ]; then
        uci set "network.$dev.proto=none"
        uci set "network.$dev.routewolf_ui=1"
        uci set "network.$dev.device=$dev"
        uci set "network.$dev.auto=$auto"
    else
        uci set "network.$dev.proto=$protocol"
        uci set "network.$dev.routewolf_ui=1"
        uci set "network.$dev.auto=0"
        uci set "network.$dev.peerdns=0"
        uci set "network.$dev.mtu=$mtu"
        uci set "network.$dev.private_key=$private"
        uci add_list "network.$dev.addresses=$AWG_IP"
        if [ "$tool" = awg ]; then
            for pair in "jc=$AWG_JC" "jmin=$AWG_JMIN" "jmax=$AWG_JMAX" "s1=$AWG_S1" "s2=$AWG_S2" \
                        "h1=$AWG_H1" "h2=$AWG_H2" "h3=$AWG_H3" "h4=$AWG_H4"; do
                [ -z "${pair#*=}" ] || uci set "network.$dev.awg_$pair"
            done
            awg_apply_optional_config "$dev"
        fi
        uci set "network.$peer=${protocol}_$dev"
        uci set "network.$peer.public_key=$public"
        [ -z "$psk" ] || uci set "network.$peer.preshared_key=$psk"
        uci set "network.$peer.endpoint_host=$AWG_ENDPOINT"
        uci set "network.$peer.endpoint_port=$port"
        uci set "network.$peer.route_allowed_ips=0"
        uci set "network.$peer.persistent_keepalive=5"
        uci add_list "network.$peer.allowed_ips=0.0.0.0/0"
        if [ "$backup" = yes ]; then
            uci set "network.$peer.persistent_keepalive=$keepalive"
        fi
    fi
    if [ "$backup" = yes ]; then
        uci set "network.$dev.routewolf_ui_backup=1"
        uci set "network.$dev.routewolf_backup_mode=$routing"
        if [ "$service" = yes ]; then uci set "network.$dev.routewolf_ui_service=1"; fi
    fi
    uci commit network
    ubus call network reload >/dev/null
    if [ "$tool" = openvpn ]; then
        if uci -q get "openvpn.$peer" >/dev/null &&
           [ "$(uci -q get "openvpn.$peer.routewolf_ui" || :)" != 1 ]; then
            fail 'The candidate OpenVPN instance name is in use.'
        fi
        ovpn_file="$state/$dev.ovpn"
        cp /etc/config/openvpn "$token_dir/openvpn"
        if [ -f "$ovpn_file" ]; then cp "$ovpn_file" "$token_dir/old.ovpn"; fi
        ovpn_changed=yes
        ubus call service delete "$(printf '{"name":"openvpn","instance":"%s"}' "$peer")" >/dev/null 2>&1 || :
        {
            cat "$token_dir/client.ovpn"
            printf '\nclient\ndev %s\ndev-type tun\nroute-nopull\nroute-noexec\nscript-security 1\ndisable-dco\n' "$dev"
        } > "$ovpn_file"
        uci set "openvpn.$peer=openvpn"
        uci set "openvpn.$peer.config=$ovpn_file"
        uci set "openvpn.$peer.routewolf_ui=1"
        uci set "openvpn.$peer.routewolf_profile=$profile"
        start_after_save=1
        [ "$backup" != yes ] || start_after_save=0
        uci set "openvpn.$peer.enabled=$start_after_save"
        uci set "openvpn.$peer.script_security=1"
        uci commit openvpn
        if [ "$backup" != yes ]; then /etc/init.d/openvpn start "$peer"; fi
    elif [ "$backup" != yes ]; then
        ifup "$dev"
    fi

    if [ "$backup" != yes ]; then
        phase verify
        reason tunnel-unreachable
        healthy=no
        for attempt in $(seq 1 25); do
            if [ "$tool" = openvpn ]; then
                if ip -4 addr show dev "$dev" 2>/dev/null | grep -q 'inet '; then
                    healthy=yes
                    break
                fi
            elif "$tool" show "$dev" latest-handshakes 2>/dev/null | awk '$2>0{ok=1} END{exit !ok}'; then
                healthy=yes
                break
            fi
            sleep 1
        done
        if [ "$healthy" != yes ]; then
            if [ "$tool" != openvpn ] && ! device_up "$dev"; then reason tunnel-start; fi
            fail 'The candidate did not complete a handshake. Previous routing restored.'
        fi
        [ "$(ip -4 route show table main default)" = "$main" ] || fail 'WAN default route changed unexpectedly.'
        if [ "$tool" = openvpn ]; then
            uci set "openvpn.$peer.enabled=$auto"
            uci commit openvpn
        else
            "$tool" set "$dev" peer "$public" persistent-keepalive "$keepalive"
            uci set "network.$peer.persistent_keepalive=$keepalive"
            uci set "network.$dev.auto=$auto"
            uci commit network
        fi
    fi

    uci set "firewall.$zone=zone"
    uci set "firewall.$zone.name=$dev"
    uci -q delete "firewall.$zone.network" || :
    if [ "$backup" = yes ]; then
        uci -q delete "firewall.$zone.device" || :
        uci add_list "firewall.$zone.device=$dev"
    else
        uci add_list "firewall.$zone.network=$dev"
    fi
    for entry in input=REJECT output=ACCEPT forward=REJECT masq=1 mtu_fix=1; do
        uci set "firewall.$zone.$entry"
    done
    uci set "firewall.$forwarding=forwarding"
    uci set "firewall.$forwarding.src=lan"
    uci set "firewall.$forwarding.dest=$dev"
    if [ "$backup" = yes ]; then
        fw4 check
        uci commit firewall
        fw4 reload
        if [ "$service" != yes ]; then
            uci set "routewolf_ui.ui.backup_device=$dev"
            uci set "routewolf_ui.ui.backup_profile=$profile"
            uci commit routewolf_ui
        fi
        done_ok=yes
        return 0
    fi
    configure_full_routing "$routing" "$lan"
    fw4 check
    uci commit firewall
    fw4 reload
    if [ -f /etc/routewolf-subscription/mode ] && [ ! -e "$state/native-active" ]; then
        stopped_singbox=yes
        /etc/init.d/routewolf-subscription stop
        /etc/init.d/routewolf-subscription-engine stop
    fi
    printf "VPN_ROUTE_DEV='%s'\nVPN_ROUTE_MTU='%s'\n" "$dev" "$mtu" > "$route.new"
    mv "$route.new" "$route"
    /usr/sbin/routewolf-route.sh
    ip -4 route show table 99 default | grep -q "dev $dev"
    # Preserve manual launch: a boot watchdog would bring the tunnel up.
    if [ "$auto" = 1 ]; then
        if [ "$tool" = openvpn ]; then
            /etc/init.d/openvpn enable
            printf "WATCHDOG_TYPE='ovpn'\nWATCHDOG_DEVICE='%s'\nWATCHDOG_UCI_IFACE='%s'\nWATCHDOG_SERVICE='openvpn'\n" "$dev" "$dev" > "$watchdog.new"
        else
            printf "WATCHDOG_TYPE='%s'\nWATCHDOG_DEVICE='%s'\nWATCHDOG_UCI_IFACE='%s'\nWATCHDOG_SERVICE='network'\n" "$tool" "$dev" "$dev" > "$watchdog.new"
        fi
        mv "$watchdog.new" "$watchdog"
        /etc/init.d/routewolf-watchdog enable >/dev/null 2>&1 || :
    else
        printf "WATCHDOG_TYPE='none'\n" > "$watchdog.new"
        mv "$watchdog.new" "$watchdog"
    fi
    uci set "routewolf_ui.ui.active_profile=$profile"
    uci set "routewolf_ui.ui.preferred_profile=$profile"
    uci set "routewolf_ui.ui.active_mode=$routing"
    uci commit routewolf_ui
    if [ "$stopped_singbox" = yes ]; then
        /etc/init.d/routewolf-subscription disable >/dev/null 2>&1 || :
        /etc/init.d/routewolf-subscription-engine disable >/dev/null 2>&1 || :
    fi
    touch "$state/native-active"
    done_ok=yes
    printf '%s\n' 'New profile activated after successful handshake.'
)

activate_existing() (
    local profile=$1 data ref proto device interface instance lan routing old_proxy=no started=no complete=no
    local staged zone candidate iface_zone
    reason interface-changed
    ref=$(uci -q get "routewolf_ui.$profile.existing_ref")
    data=$("$lib/interfaces.sh" lookup "$ref")
    [ -n "$data" ] || return 1
    IFS='|' read -r _ proto device interface instance <<EOF
$data
EOF
    [ "$(uci -q get "routewolf_ui.$profile.protocol")" = "$proto" ] || return 1
    routing=$(uci -q get "routewolf_ui.$profile.routing")
    case "$routing" in full|routewolf|inverse) ;; *) return 1 ;; esac
    [ -z "$(uci changes firewall)" ] || return 1
    lan=$(ubus call network.interface.lan status | jsonfilter -e '@.l3_device')
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac

    staged=$(mktemp -d /tmp/routewolf-ui-existing.XXXXXX)
    cp /etc/config/firewall "$staged/firewall"
    for file in "$route" "$watchdog" "$state/full.nft"; do
        [ ! -e "$file" ] || cp "$file" "$staged/${file##*/}"
    done
    cleanup_reference() {
        if [ "$complete" = no ]; then
            uci -q revert firewall || :
            cp "$staged/firewall" /etc/config/firewall
            for file in "$route" "$watchdog" "$state/full.nft"; do
                if [ -e "$staged/${file##*/}" ]; then cp "$staged/${file##*/}" "$file"; else rm -f "$file"; fi
            done
            if [ "$started" = yes ]; then
                case "$proto" in
                    wireguard|amneziawg) ifdown "$interface" || : ;;
                    openvpn)
                        [ -z "$instance" ] || ubus call service delete "$(printf '{"name":"openvpn","instance":"%s"}' "$instance")" >/dev/null 2>&1 || :
                        ;;
                esac
            fi
            ip -4 route del default dev "$device" table 99 >/dev/null 2>&1 || :
            fw4 reload || :
            /usr/sbin/routewolf-route.sh >/dev/null 2>&1 || :
            if [ "$old_proxy" = yes ]; then
                /etc/init.d/routewolf-subscription-engine start >/dev/null 2>&1 || :
                /etc/init.d/routewolf-subscription start >/dev/null 2>&1 || :
            fi
        fi
        rm -rf "$staged"
    }
    trap cleanup_reference EXIT
    trap 'exit 1' HUP INT TERM
    reason tunnel-start
    phase start
    if ! device_up "$device"; then
        case "$proto" in
            wireguard|amneziawg)
                load_network_protocol "$proto"
                ifup "$interface"
                started=yes
                ;;
            openvpn)
                if [ -n "$instance" ]; then
                    /etc/init.d/openvpn start "$instance"; started=yes
                elif [ -n "$interface" ]; then ifup "$interface"; fi
                ;;
            outline) [ -n "$interface" ] && ifup "$interface" ;;
        esac
    fi
    reason tunnel-unreachable
    phase verify
    for attempt in $(seq 1 20); do
        if device_up "$device" && ip -4 addr show dev "$device" | grep -q 'inet '; then break; fi
        sleep 1
    done
    device_up "$device" && ip -4 addr show dev "$device" | grep -q 'inet ' || return 1
    if [ "$routing" != full ] &&
        ip -4 route show table main dev "$device" | grep -Eq '^(default|0\.0\.0\.0/1|128\.0\.0\.0/1)( |$)'; then
        reason interface-default
        return 1
    fi

    reason route-unavailable
    uci -q delete firewall.routewolf_ui_existing || :
    uci -q delete firewall.routewolf_ui_existing_lan || :
    zone=
    for candidate in $(uci -q show firewall | sed -n 's/^firewall\.\(.*\)=zone$/\1/p'); do
        iface_zone=$(uci -q get "firewall.$candidate.network" || :)
        case " $iface_zone " in *" $interface "*) [ -z "$interface" ] || zone=$(uci -q get "firewall.$candidate.name" || :) ;; esac
        iface_zone=$(uci -q get "firewall.$candidate.device" || :)
        case " $iface_zone " in *" $device "*) zone=$(uci -q get "firewall.$candidate.name" || :) ;; esac
        [ -z "$zone" ] || break
    done
    if [ -z "$zone" ]; then
        zone=rw_existing
        uci set firewall.routewolf_ui_existing=zone
        uci set "firewall.routewolf_ui_existing.name=$zone"
        uci set "firewall.routewolf_ui_existing.device=$device"
        for entry in input=REJECT output=ACCEPT forward=REJECT masq=1 mtu_fix=1; do
            uci set "firewall.routewolf_ui_existing.$entry"
        done
    fi
    uci set firewall.routewolf_ui_existing_lan=forwarding
    uci set firewall.routewolf_ui_existing_lan.src=lan
    uci set "firewall.routewolf_ui_existing_lan.dest=$zone"
    configure_full_routing "$routing" "$lan"
    fw4 check
    uci commit firewall
    fw4 reload
    printf "VPN_ROUTE_DEV='%s'\n" "$device" > "$route.new"
    mv "$route.new" "$route"
    /usr/sbin/routewolf-route.sh
    ip -4 route show table 99 default dev "$device" | grep -q '^default'
    if [ -f /etc/routewolf-subscription/mode ] && [ ! -e "$state/native-active" ]; then
        old_proxy=yes
        /etc/init.d/routewolf-subscription stop
        /etc/init.d/routewolf-subscription-engine stop
        /etc/init.d/routewolf-subscription disable
        /etc/init.d/routewolf-subscription-engine disable
    fi
    printf "WATCHDOG_TYPE='none'\n" > "$watchdog.new"
    mv "$watchdog.new" "$watchdog"
    uci set "routewolf_ui.ui.active_profile=$profile"
    uci set "routewolf_ui.ui.preferred_profile=$profile"
    uci set "routewolf_ui.ui.active_mode=$routing"
    uci commit routewolf_ui
    touch "$state/native-active"
    complete=yes
)

case "${1:-}" in
    prune) prune_wireguard_slots ;;
    retire) retire_wireguard_slot "$2" ;;
    backup) native_profile "$2" yes ;;
    service) native_profile "$2" service ;;
    activate)
        case "${2:-}" in ''|*[!a-zA-Z0-9_]*) exit 2 ;; esac
        if [ -n "$(uci -q get "routewolf_ui.$2.existing_ref" || :)" ]; then
            activate_existing "$2"
            exit "$?"
        fi
        case "$(uci -q get "routewolf_ui.$2.protocol" || :)" in
            singbox|vless|outline) exec "$lib/singbox.sh" "$2" ;;
        esac
        native_profile "$2"
        ;;
    *) exit 2 ;;
esac
