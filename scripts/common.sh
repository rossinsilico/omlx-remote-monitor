# Shared by both installers. Each one owns only its own login agent.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
domain="gui/$(id -u)"
bundle=io.github.rossinsilico.omlx-remote-monitor
config="$HOME/.config/omlx-remote-monitor"
agents="$HOME/Library/LaunchAgents"

fail() { echo "$*" >&2; exit 1; }

prepare() {
    label="$bundle.$1"
    plist="$agents/$label.plist"
    [[ "$(uname)" == Darwin && $EUID != 0 ]] || fail "Run as the logged-in Mac user."
    launchctl print "$domain" >/dev/null || fail "Sign in to the Mac first."
    mkdir -p "$config" "$agents"
    [[ -O "$config" && ! -L "$config" ]] || fail "Unsafe configuration directory."
    chmod 700 "$config"
}

stop_previous() {
    if launchctl print "$domain/$label" >/dev/null 2>&1; then
        launchctl bootout "$domain/$label"
    fi
}

start_agent() {
    local temp
    temp=$(mktemp "$agents/.$label.XXXXXX")
    plutil -create xml1 "$temp"
    plutil -insert Label -string "$label" "$temp"
    plutil -insert ProgramArguments -array "$temp"
    plutil -insert ProgramArguments.0 -string "$1" "$temp"
    plutil -insert RunAtLoad -bool YES "$temp"
    plutil -insert KeepAlive -dictionary "$temp"
    plutil -insert KeepAlive.SuccessfulExit -bool NO "$temp"
    if [[ "$label" == "$bundle.client" ]]; then
        plutil -insert AssociatedBundleIdentifiers -array "$temp"
        plutil -insert AssociatedBundleIdentifiers.0 -string "$bundle" "$temp"
    fi
    plutil -lint -s "$temp"
    mv -f "$temp" "$plist"
    launchctl bootstrap "$domain" "$plist"
}

check_feed() {
    printf 'Authorization: Bearer %s\n' "$1" |
        curl -q --noproxy '*' --max-time 10 -fsS -H @- "$2" -o /dev/null
}
