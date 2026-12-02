#!/bin/sh

phase() {
    [ -n "${RW_JOB_STATE:-}" ] || return 0
    printf '%s\n' "$1" > "$RW_JOB_STATE/phase.new" &&
        mv "$RW_JOB_STATE/phase.new" "$RW_JOB_STATE/phase"
}

# Only fixed diagnostic identifiers cross RPC. Raw provider/tool output can
# contain credentials and goes into the existing restricted local logs.
reason() {
    [ -n "${RW_JOB_STATE:-}" ] || return 0
    printf '%s\n' "$1" > "$RW_JOB_STATE/reason.new" &&
        mv "$RW_JOB_STATE/reason.new" "$RW_JOB_STATE/reason"
}

present() {
    command -v "$1" >/dev/null 2>&1
}

network_protocol_loaded() {
    case "$1" in
        amneziawg|wireguard)
            [ -n "$(ubus call network get_proto_handlers 2>/dev/null | jsonfilter -e "@.$1" 2>/dev/null)" ]
            ;;
        *) return 0 ;;
    esac
}

network_routing_ready() {
    ip -4 route show table main default 2>/dev/null | grep -q '^default' &&
        [ "$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@.up')" = true ]
}

load_network_protocol() {
    local attempt
    network_protocol_loaded "$1" && return 0
    phase network-restart
    reason network-restart-required
    /etc/init.d/network restart >/dev/null 2>&1 || return 1
    for attempt in $(seq 1 45); do
        if network_protocol_loaded "$1" && network_routing_ready; then return 0; fi
        sleep 1
    done
    network_protocol_loaded "$1" || return 1
    reason network-not-ready
    return 1
}

protocol_handler_present() {
    case "$1" in wireguard|amneziawg|awg) ;; *) return 1 ;; esac
    [ -r "/lib/netifd/proto/$1.sh" ] || [ -r "/lib/netifd/proto/$1.uc" ]
}

missing_components() {
    case "$1" in
        wireguard)
            if ! present wg || ! protocol_handler_present wireguard; then
                printf '%s\n' wireguard-tools kmod-wireguard
            fi
            ;;
        amneziawg)
            if ! present awg || { ! protocol_handler_present amneziawg && ! protocol_handler_present awg; }; then
                printf '%s\n' amneziawg-tools kmod-amneziawg
            fi
            ;;
        openvpn)
            present openvpn || printf '%s\n' openvpn-openssl
            [ -c /dev/net/tun ] || printf '%s\n' kmod-tun
            ;;
        singbox|outline)
            present sing-box || printf '%s\n' sing-box-tiny
            [ -c /dev/net/tun ] || printf '%s\n' kmod-tun
            ;;
        vless)
            present xray || printf '%s\n' xray-core
            present curl || printf '%s\n' curl ca-bundle
            [ -c /dev/net/tun ] || printf '%s\n' kmod-tun
            ;;
        *) return 2 ;;
    esac
}

missing_backup_tools() {
    ip -4 rule help 2>&1 | grep -qw oif || printf '%s\n' ip-tiny
    case "$1" in
        singbox|outline) present curl || printf '%s\n' curl ca-bundle ;;
    esac
}

prepare_package_index() {
    local missing
    missing=$(missing_components "$1") || return 1
    if [ -n "$missing" ]; then
        phase packages
        reason package-install
        # One feed can be down even though the feeds for this component
        # succeeded or a usable signed index is already cached.
        pkg_update || :
    fi
}
