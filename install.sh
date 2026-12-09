#!/bin/sh
# Download a bounded installer, never the complete repository into router RAM.
umask 077
REPO=dagmagnat/RouteWolf
BRANCH=${ROUTEWOLF_BRANCH:-main}
case "$BRANCH" in main|testing) ;; *) echo 'Error: select main or testing.' >&2; exit 1 ;; esac
export ROUTEWOLF_BRANCH="$BRANCH"
if [ "$BRANCH" = testing ]; then
    printf '%s\n' 'RouteWolf Beta — установка beta-версии' \
        'Здесь тестируются новые функции. Они ещё в разработке и могут работать нестабильно.' \
        'Beta: new features are under development and may be unstable.'
else
    printf '%s\n' 'RouteWolf — стабильная версия / Stable (main)'
fi
DIR=$(CDPATH= cd "$(dirname "$0")" 2>/dev/null && pwd)
CHECK_ONLY=no
if [ "${1:-}" = --check-download ]; then CHECK_ONLY=yes; shift; fi
run_installer() {
    local rc=0
    if [ "$CHECK_ONLY" = yes ]; then
        echo 'RouteWolf: download checks passed; installer was NOT started.'
        return 0
    fi
    if [ -t 0 ]; then sh ./routewolf-install.sh "$@" || rc=$?
    elif ( : </dev/tty ) 2>/dev/null; then sh ./routewolf-install.sh "$@" </dev/tty || rc=$?
    else sh ./routewolf-install.sh "$@" || rc=$?; fi
    if [ "$rc" = 0 ] && [ "$BRANCH" = testing ]; then
        printf '%s\n' 'RouteWolf Beta установлена. Выбран канал Beta; новые функции могут работать нестабильно.'
    fi
    return "$rc"
}
if [ "${0##*/}" = install.sh ] && [ -f "$DIR/routewolf-install.sh" ]; then
    cd "$DIR" || exit 1
    run_installer "$@"
    exit $?
fi
fail() { echo "RouteWolf: $*" >&2; exit 1; }
number() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 12 ]; }
resources_ok() {
    local need=$1 available space
    available=$(awk '/^MemAvailable:/ {print $2; exit}' /proc/meminfo)
    space=$(df -Pk "$work" 2>/dev/null | awk 'NR==2 {print $4}')
    number "$available" && number "$space" || fail 'Cannot measure available RAM or temporary space.'
    [ "$available" -ge "$((need + 8192))" ] ||
        fail "Not enough available RAM (${available} KiB; need $((need + 8192)) KiB). Installation not started."
    [ "$space" -ge "$((need + 1024))" ] ||
        fail "Not enough temporary space (${space} KiB). Installation not started."
}
try_fetch() {
    local dest=$1 limit=$2
    shift 2
    rm -f "$dest"
    # A 512-byte block cap also works on shells using KiB (at most 2x in flight).
    if (ulimit -f "$(((limit + 511) / 512))" && exec "$@") &&
        [ -s "$dest" ] && [ "$(wc -c <"$dest")" -le "$limit" ]; then return 0; fi
    rm -f "$dest"
    return 1
}
fetch() {
    local url=$1 dest=$2 limit=$3 native wget_path
    native=$(command -v uclient-fetch 2>/dev/null)
    [ ! -x /bin/uclient-fetch ] || native=/bin/uclient-fetch
    if [ -n "$native" ] && try_fetch "$dest" "$limit" "$native" -T 25 -O "$dest" "$url"; then return 0; fi
    if command -v curl >/dev/null 2>&1 &&
        try_fetch "$dest" "$limit" curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 90 --max-filesize "$limit" -o "$dest" "$url"; then return 0; fi
    wget_path=$(command -v wget 2>/dev/null)
    if [ -n "$wget_path" ] && { [ -z "$native" ] || [ ! "$wget_path" -ef "$native" ]; }; then
        try_fetch "$dest" "$limit" "$wget_path" -T 25 -O "$dest" "$url" && return 0
    fi
    return 1
}
lock=/tmp/routewolf-bootstrap.lock
mkdir "$lock" 2>/dev/null || fail 'Another bootstrap is running (or its lock remains). Do not run installers concurrently.'
work=$(mktemp -d /tmp/routewolf-install.XXXXXX) || { rmdir "$lock"; exit 1; }
source_dir=
trap 'cd /; [ -z "$source_dir" ] || rm -rf "$source_dir"; rm -rf "$work"; rmdir "$lock"' EXIT
trap 'exit 1' HUP INT TERM
base="https://raw.githubusercontent.com/$REPO/$BRANCH/releases"
manifest="$work/install.manifest"
resources_ok 256
fetch "$base/install-current.manifest" "$manifest" 4096 || fail 'Cannot fetch compact installer manifest over HTTPS; retry later.'
field() { sed -n "s/^$1=//p" "$manifest"; }
[ "$(field format)" = 1 ] || fail 'Invalid installer manifest format.'
name=$(field archive); digest=$(field sha256); size=$(field bytes); staging=$(field staging_kib)
case "$name" in routewolf-install-v[0-9]*-r[0-9]*.tar.gz) ;; *) fail 'Invalid installer archive name.' ;; esac
case "$name" in *[!a-zA-Z0-9.-]*) fail 'Unsafe installer archive name.' ;; esac
case "$digest" in *[!a-f0-9]*|'') fail 'Invalid installer checksum.' ;; esac
[ "${#digest}" = 64 ] || fail 'Invalid installer checksum length.'
number "$size" && number "$staging" || fail 'Invalid installer size.'
[ "$size" -gt 0 ] && [ "$size" -le 2097152 ] && [ "$staging" -gt 0 ] && [ "$staging" -le 8192 ] ||
    fail 'Compact installer exceeds supported resource limits.'
compressed_kib=$(((size + 1023) / 1024))
total=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo)
number "$total" || fail 'Cannot measure total RAM.'
if [ "$total" -le 65536 ] && [ -d /overlay ]; then
    # Keep package-index and runtime headroom on 64 MiB devices. Only temporary
    # installer sources go to overlay, never running services or user settings.
    flash=$(df -Pk /overlay 2>/dev/null | awk 'NR==2 {print $4}')
    number "$flash" && [ "$flash" -ge "$((staging + 4096))" ] ||
        fail 'Not enough flash for low-memory staging and installation reserve.'
    source_dir=$(mktemp -d /overlay/routewolf-install.XXXXXX) || exit 1
    extraction_ram=512
    echo 'RouteWolf: 64 MiB device; temporary installer sources will use flash.'
else
    source_dir="$work/source"
    mkdir "$source_dir" || exit 1
    extraction_ram=$staging
fi
resources_ok "$((compressed_kib + extraction_ram))"
archive="$work/installer.tar.gz"
echo "RouteWolf: downloading compact $BRANCH installer ($compressed_kib KiB)..."
verified=no
for attempt in 1 2; do
    resources_ok "$((compressed_kib + extraction_ram))"
    if fetch "$base/$name" "$archive" "$((size + 1024))" &&
        [ "$(wc -c <"$archive")" -eq "$size" ] &&
        [ "$(sha256sum "$archive" | awk '{print $1}')" = "$digest" ] &&
        gzip -t "$archive" >/dev/null 2>&1; then verified=yes; break; fi
    rm -f "$archive"
    echo 'RouteWolf: compact download incomplete or checksum mismatch; retrying.' >&2
done
[ "$verified" = yes ] || fail 'Compact installer verification failed. Installation not started.'
resources_ok "$extraction_ram"
tar -xzf "$archive" -C "$source_dir" || fail 'Compact archive extraction failed. Installation not started.'
rm -f "$archive"
[ -f "$source_dir/routewolf-install.sh" ] || fail 'Installer missing from compact archive.'
echo "RouteWolf: verified compact archive; extracted staging budget ${staging} KiB."
cd "$source_dir" || exit 1
run_installer "$@"
