#!/bin/bash
source "$(dirname "$0")/common.sh" || exit 1
host=${1:-}
part='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
dashboard=false
if [[ $# == 2 && $2 == --dashboard ]]; then dashboard=true
elif [[ $# != 1 ]]; then fail "Usage: ./scripts/install-client.sh mini.example.ts.net [--dashboard]"
fi
[[ $host =~ ^$part\.$part\.ts\.net$ ]] || fail "Expected a Tailscale DNS name."
prepare client
app="oMLX Remote Monitor.app"
codesign --verify --strict "dist/$app" || fail "Run ./scripts/build.sh first."

if [[ -t 0 ]]; then
    printf 'Monitoring token (hidden): ' >&2
fi
IFS= read -rs token || [[ -n "$token" ]] || fail "Missing token."
if [[ -t 0 ]]; then echo >&2; fi
[[ "$token" =~ ^[a-f0-9]{64}$ ]] || fail "Invalid monitoring token."
configuration=$(printf '{"host":"%s","token":"%s","dashboard":%s}\n' "$host" "$token" "$dashboard")
unset token
printf '%s\n' "$configuration" | "dist/$app/Contents/MacOS/OMLXRemoteMonitor" --check - >/dev/null ||
    fail "Check the host, monitoring token, and Tailscale connection."

mkdir -p "$HOME/Applications"
temp=$(mktemp "$config/.client.XXXXXX")
printf '%s\n' "$configuration" > "$temp"
unset configuration
stop_previous
ditto "dist/$app" "$HOME/Applications/$app"
codesign --verify --strict "$HOME/Applications/$app"
mv -f "$temp" "$config/client.json"
exe="$HOME/Applications/$app/Contents/MacOS/OMLXRemoteMonitor"
"$exe" --check >/dev/null
start_agent "$exe"
echo "oMLX Remote Monitor is installed. Look in the menu bar."
