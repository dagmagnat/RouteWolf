#!/bin/sh
# Real kernel handshake on loopback; no addresses, routes or firewall changes.
set -eu
for name in rwtesta rwtestb; do
    if ip link show "$name" >/dev/null 2>&1; then
        echo "Refusing to replace existing interface $name" >&2; exit 1
    fi
done
umask 077
scratch=$(mktemp -d /tmp/routewolf-awg-smoke.XXXXXX)
cleanup() {
    ip link del rwtesta 2>/dev/null || true
    ip link del rwtestb 2>/dev/null || true
    rm -f "$scratch/a.key" "$scratch/b.key" "$scratch/a.pub" "$scratch/b.pub" \
        "$scratch/header.key" "$scratch/a.conf" "$scratch/b.conf"
    rmdir "$scratch"
}
trap cleanup EXIT HUP INT TERM
awg genkey > "$scratch/a.key"
awg genkey > "$scratch/b.key"
awg genkey > "$scratch/header.key"
awg pubkey < "$scratch/a.key" > "$scratch/a.pub"
awg pubkey < "$scratch/b.key" > "$scratch/b.pub"
for name in a b; do
    if [ "$name" = a ]; then peer=b; listen=61500; endpoint=61501; else peer=a; listen=61501; endpoint=61500; fi
    cat > "$scratch/$name.conf" <<EOF
[Interface]
PrivateKey = $(cat "$scratch/$name.key")
ListenPort = $listen
Jc = 4
Jmin = 40
Jmax = 120
S1 = 16
S2 = 16
S3 = 16
S4 = 16
H1 = 1
H2 = 2
H3 = 3
H4 = 4
HeaderProtectionKey = $(cat "$scratch/header.key")
ContentPaddingAddition = 0-32
RandomTrailers = on
I1 = <r 32>
[Peer]
PublicKey = $(cat "$scratch/$peer.pub")
Endpoint = 127.0.0.1:$endpoint
AllowedIPs = 198.18.221.1/32
PersistentKeepalive = 1
EOF
    ip link add "rwtest$name" type amneziawg
    awg setconf "rwtest$name" "$scratch/$name.conf"
done
ip link set rwtesta up
ip link set rwtestb up
i=0
while [ "$i" -lt 12 ]; do
    if awg show rwtesta latest-handshakes | awk '$2>0 {ok=1} END {exit !ok}' && \
       awg show rwtestb latest-handshakes | awk '$2>0 {ok=1} END {exit !ok}'; then
        echo 'PASS: AWG 3.1 kernel peers completed authenticated loopback handshakes.'
        exit 0
    fi
    i=$((i + 1)); sleep 1
done
echo 'FAIL: no authenticated loopback handshake within 12 seconds.' >&2
exit 1
