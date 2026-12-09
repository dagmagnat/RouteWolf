#!/bin/sh
# Public Beta entry point. The internal Git branch remains testing.
umask 077
printf '%s\n' 'RouteWolf Beta — установка beta-версии' \
    'Новые функции ещё в разработке и могут работать нестабильно.' \
    'Beta: new features are under development and may be unstable.'
export ROUTEWOLF_BRANCH=testing
dir=$(CDPATH= cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -f "$dir/install.sh" ] && [ -f "$dir/routewolf-install.sh" ]; then
    exec sh "$dir/install.sh" "$@"
fi
work=$(mktemp -d /tmp/routewolf-beta.XXXXXX) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
url=https://raw.githubusercontent.com/dagmagnat/RouteWolf/testing/install.sh
ok=0
if [ -x /bin/uclient-fetch ]; then
    (ulimit -f 256 && exec /bin/uclient-fetch -T 25 -O "$work/install.sh" "$url") && ok=1
fi
if [ "$ok" != 1 ] && command -v curl >/dev/null 2>&1; then
    (ulimit -f 256 && exec curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 8 --max-time 75 --max-filesize 131072 "$url" -o "$work/install.sh") && ok=1
fi
if [ "$ok" != 1 ] || [ ! -s "$work/install.sh" ] ||
    [ "$(wc -c <"$work/install.sh")" -gt 131072 ] || ! sh -n "$work/install.sh"; then
    echo 'RouteWolf Beta: не удалось загрузить проверяемый установщик. Повторите позже; стабильный канал не выбран.' >&2
    exit 1
fi
sh "$work/install.sh" "$@"
