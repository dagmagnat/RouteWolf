#!/bin/sh
# Manual updates install RouteWolf and the LuCI panel as one project.
set -eu
umask 077
base=https://github.com/dagmagnat/RouteWolf/releases
agent=/usr/sbin/routewolf-stable-update.sh
state=/etc/routewolf
channel=${ROUTEWOLF_BRANCH:-$(cat "$state/channel" 2>/dev/null || echo main)}
case "$channel" in main|testing) ;; *) echo 'Unknown update channel; use main or testing.' >&2; exit 2 ;; esac
export ROUTEWOLF_BRANCH="$channel"
mirrors="https://raw.githubusercontent.com/dagmagnat/RouteWolf/$channel/releases"
routewolf_save_channel() {
    local channel=$1 directory=${2:-/etc/routewolf} previous
    case "$channel" in main|testing) ;; *) return 2 ;; esac
    mkdir -p "$directory" || return 1
    if [ "$channel" = testing ]; then
        if [ ! -f "$directory/testing-previous-auto" ]; then
            previous=1
            grep -qx 'AUTO_CODE_UPDATES=0' "$directory/update.conf" 2>/dev/null && previous=0
            printf '%s\n' "$previous" > "$directory/testing-previous-auto" || return 1
        fi
        printf 'AUTO_CODE_UPDATES=0\n' > "$directory/update.conf" || return 1
    elif [ -f "$directory/testing-previous-auto" ]; then
        previous=$(cat "$directory/testing-previous-auto")
        case "$previous" in 0|1) ;; *) return 1 ;; esac
        printf 'AUTO_CODE_UPDATES=%s\n' "$previous" > "$directory/update.conf" || return 1
        rm -f "$directory/testing-previous-auto"
    fi
    printf '%s\n' "$channel" > "$directory/channel.new" &&
        mv "$directory/channel.new" "$directory/channel"
}

mode=check
requested=
panel=0
console=0
auto_panel=0

case "${1:-}" in
    '') requested=60; panel=1 ;;
    check|--luci) requested=60; panel=1; shift ;;
    --luci-auto) requested=60; panel=1; auto_panel=1; shift ;;
    --console) requested=60; console=1; shift ;;
    --version) requested=${2:-}; [ -n "$requested" ] || exit 2; shift 2 ;;
    --auto|--lists-auto|--code-auto) mode=$1; shift ;;
esac
[ "$#" -eq 0 ] || { echo 'Usage: update.sh [--luci|--luci-auto|--console|--version VERSION|--lists-auto|--code-auto]' >&2; exit 2; }
if [ -n "$requested" ]; then
    case "$requested" in 0*|*[!0-9]*) exit 2 ;; esac
    [ "${#requested}" -le 6 ] && [ "$requested" -ge 60 ] || exit 2
elif [ -x "$agent" ]; then
    exec "$agent" "$mode"
elif [ "$mode" = --lists-auto ] || [ "$mode" = --auto ]; then
    [ ! -x /etc/init.d/routewolf ] || /etc/init.d/routewolf start
    exit "$?"
fi

if [ "$auto_panel" = 1 ]; then
    [ "$channel" = main ] && [ "$(cat "$state/channel" 2>/dev/null || echo main)" = main ] || exit 0
    grep -qx 'AUTO_CODE_UPDATES=0' "$state/update.conf" 2>/dev/null && exit 0
    [ "$(cat "$state/runtime_version" 2>/dev/null || :)" = "$requested" ] || exit 0
fi

if [ ! -x /etc/init.d/routewolf ] && [ ! -f "$state/route.conf" ] &&
   [ ! -f /etc/domain-routing-route.conf ]; then
    echo 'No existing RouteWolf installation found. Run install.sh for a new setup.' >&2
    exit 1
fi

fetch() {
    url=$1 dest=$2 limit=$3
    rm -f "$dest"
    if command -v curl >/dev/null 2>&1; then
        (ulimit -f "$(((limit+511)/512))"; exec curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 8 --max-time 75 --max-filesize "$limit" "$url" -o "$dest") &&
            [ -s "$dest" ] && [ "$(wc -c <"$dest")" -le "$limit" ] && return 0
        rm -f "$dest"
    fi
    [ -x /bin/uclient-fetch ] &&
        (ulimit -f "$(((limit+511)/512))"; exec /bin/uclient-fetch -T 30 -O "$dest" "$url") >/dev/null 2>&1 &&
        [ -s "$dest" ] && [ "$(wc -c <"$dest")" -le "$limit" ]
}

verify() {
    expected=$(field "$1" "${3:-$work/manifest}")
    printf '%s\n' "$expected" | grep -Eq '^[0-9a-f]{64}$' &&
        [ "$(sha256sum "$2" | awk '{print $1}')" = "$expected" ]
}

field() { sed -n "s/^$1=//p" "${2:-$work/manifest}"; }

available=$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)
case "$available" in ''|*[!0-9]*) available=0 ;; esac
[ "$available" -ge 8192 ] || { echo 'Less than 8 MiB available RAM; existing project retained' >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || exit 1
work=$(mktemp -d /tmp/routewolf-update.XXXXXX)
lock=/tmp/routewolf-project-update.lock
if ! mkdir "$lock" 2>/dev/null; then rm -rf "$work"; exit 75; fi
printf '%s\n' "$$" > "$lock/pid"
trap 'rm -rf "$work"; rm -f "$lock/pid"; rmdir "$lock"' EXIT
trap 'exit 1' HUP INT TERM

manifest="$base/latest/download/stable.manifest"
[ -z "$requested" ] || manifest="$base/download/v$requested/stable.manifest"
[ "$requested" != 60 ] || manifest="$mirrors/v60.manifest"
fetch "$manifest" "$work/manifest" 4096 ||
    { echo 'Release unavailable; existing project retained.' >&2; exit 1; }
[ "$(field format)" = 1 ] || exit 1
version=$(field version)
case "$version" in ''|0*|*[!0-9]*) exit 1 ;; esac
[ "${#version}" -le 6 ] && [ "${requested:-$version}" = "$version" ] || exit 1
release="$base/download/v$version"
current=$(cat "$state/runtime_version" 2>/dev/null || :)
if [ "$requested" = 60 ] && { [ "$panel" = 1 ] || [ "$console" = 1 ] || [ "$current" != "$version" ]; }; then
    fetch "$mirrors/luci-current.manifest" "$work/luci.manifest" 4096 &&
        [ "$(field format "$work/luci.manifest")" = 1 ] &&
        [ "$(field version "$work/luci.manifest")" = "$version" ] &&
        field luci_archive "$work/luci.manifest" | grep -Eq '^routewolf-luci-v60-r[0-9]+\.tar\.gz$' ||
        { echo 'LuCI release manifest unavailable or invalid.' >&2; exit 1; }
    archive=$(field luci_archive "$work/luci.manifest")
    panel_sha=$(field luci_sha256 "$work/luci.manifest")
    if [ "$auto_panel" = 1 ]; then
        # A normal stable revision remains manual until explicitly approved for overnight repair.
        if ! fetch "$mirrors/luci-repair.manifest" "$work/luci.repair" 4096 ||
            ! cmp -s "$work/luci.manifest" "$work/luci.repair"; then
            echo 'No overnight repair approved for the current stable revision.'
            exit 0
        fi
        installed=$(cat "$state/luci_archive" 2>/dev/null || :)
        case "$installed" in
            routewolf-luci-v60-r*.tar.gz)
                installed=${installed#routewolf-luci-v60-r}; installed=${installed%.tar.gz}
                new=${archive#routewolf-luci-v60-r}; new=${new%.tar.gz}
                if [ "$installed" -gt "$new" ] 2>/dev/null; then exit 0; fi
                ;;
        esac
    fi
    if [ "$current" = "$version" ] && [ "$panel" = 1 ] &&
        [ "$(cat "$state/luci_revision" 2>/dev/null || :)" = "$panel_sha" ] &&
        [ "$(cat "$state/channel" 2>/dev/null || echo main)" = "$channel" ] &&
        [ -x /usr/libexec/rpcd/routewolf_ui ] && [ -x /usr/libexec/routewolf-ui/interfaces.sh ]; then
        echo 'RouteWolf и панель LuCI уже обновлены.'
        exit 0
    fi
fi
if [ "$requested" = 60 ] && [ "$current" != "$version" ]; then
    runtime="routewolf-v$version.tar.gz"
    [ "$(field archive)" = "$runtime" ] &&
        fetch "$mirrors/routewolf-migrate-v$version-r3.sh" "$work/agent" 131072 &&
        verify upgrade_agent_sha256 "$work/agent" "$work/luci.manifest" && sh -n "$work/agent" &&
        fetch "$mirrors/$runtime" "$work/runtime.tgz" 1048576 &&
        verify archive_sha256 "$work/runtime.tgz" ||
        { echo 'Could not download or verify the v60 runtime; existing project retained.' >&2; exit 1; }
elif [ -z "$requested" ] || [ "$current" != "$version" ]; then
    fetch "$release/routewolf-stable-update.sh" "$work/agent" 131072 &&
        verify agent_sha256 "$work/agent" && sh -n "$work/agent" || exit 1
fi

if [ -z "$requested" ]; then
    sh "$work/agent" "$mode"
    exit "$?"
fi

if [ "$panel" = 1 ] || [ "$console" = 1 ]; then
    fetch "$mirrors/$archive" "$work/luci.tar.gz" 1048576 &&
        verify luci_sha256 "$work/luci.tar.gz" "$work/luci.manifest" ||
        { echo 'Could not download or verify the LuCI panel; existing project retained.' >&2; exit 1; }
    mkdir "$work/luci"
    if [ "$console" = 1 ]; then
        # This revisioned archive also carries fixes for the console runtime.
        tar -xzf "$work/luci.tar.gz" -C "$work/luci" runtime/routewolf-watchdog.sh runtime/routewolf-healthcheck.sh luci-app-routewolf/root/usr/libexec/routewolf-ui/youtube.sh update.sh project-entrypoint.sh
        for script in "$work/luci"/runtime/*.sh "$work/luci/luci-app-routewolf/root/usr/libexec/routewolf-ui/youtube.sh"; do
            sh -n "$script"
        done
    else
        tar -xzf "$work/luci.tar.gz" -C "$work/luci"
        sh -n "$work/luci/routewolf-install.sh"
    fi
fi
if [ "$current" != "$version" ]; then
    if [ "$requested" = 60 ]; then
        sh "$work/agent" --release-local "$version" "$work/runtime.tgz" "$work/manifest"
    else
        sh "$work/agent" --release "$version"
    fi
fi
[ "$(cat "$state/runtime_version" 2>/dev/null)" = "$version" ] ||
    { echo 'Runtime has not reached the requested release; retry the update.' >&2; exit 1; }
if [ "$panel" = 1 ]; then
    if [ "$channel" = main ] && [ -x /etc/init.d/routewolf-ui-services ] &&
        [ ! -f "$work/luci/luci-app-routewolf/root/usr/libexec/routewolf-ui/services.sh" ]; then
        /etc/init.d/routewolf-ui-services stop || exit 1
        /etc/init.d/routewolf-ui-services disable || exit 1
    fi
    sh "$work/luci/routewolf-install.sh" --luci-panel
    printf '%s\n' "$panel_sha" > "$state/luci_revision.new"
    mv "$state/luci_revision.new" "$state/luci_revision"
    printf '%s\n' "$archive" > "$state/luci_archive.new"
    mv "$state/luci_archive.new" "$state/luci_archive"
    echo "RouteWolf обновлён: $archive"
fi
if [ "$console" = 1 ]; then
    for script in "$work/luci"/runtime/*.sh "$work/luci/luci-app-routewolf/root/usr/libexec/routewolf-ui/youtube.sh"; do
        name=${script##*/}
        [ "$name" != youtube.sh ] || name=routewolf-youtube.sh
        dest="/usr/sbin/$name"
        cmp -s "$script" "$dest" && [ -x "$dest" ] && continue
        staged=$(mktemp "$dest.XXXXXX")
        if ! cp "$script" "$staged" || ! chmod 755 "$staged" || ! mv -f "$staged" "$dest"; then
            rm -f "$staged"
            exit 1
        fi
    done
    mkdir -p /usr/libexec/routewolf
    for pair in 'update.sh:/usr/libexec/routewolf/project-update.sh' 'project-entrypoint.sh:/usr/sbin/routewolf-update.sh'; do
        source=${pair%%:*}; dest=${pair#*:}
        sh -n "$work/luci/$source" || exit 1
        staged=$(mktemp "$dest.XXXXXX")
        cp "$work/luci/$source" "$staged" && chmod 755 "$staged" && mv -f "$staged" "$dest" || { rm -f "$staged"; exit 1; }
    done
    echo "RouteWolf console scripts updated from $archive"
fi

routewolf_save_channel "$channel" "$state"
