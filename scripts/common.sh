# shellcheck shell=bash
# Shared by the installers. Each one owns only its own login agent.
set -euo pipefail
umask 077
scripts_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
cd "$scripts_dir/.."
export PATH="${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
domain="gui/$(id -u)"
bundle=io.github.rossinsilico.omlx-remote-monitor
config="$HOME/.config/omlx-remote-monitor"
agents="$HOME/Library/LaunchAgents"
stage=
preserve_stage=false

fail() { printf '%s\n' "$*" >&2; exit 1; }

prepare() {
    label="$bundle.$1"
    plist="$agents/$label.plist"
    [[ "$(uname)" == Darwin && $EUID != 0 ]] || fail "Run as the logged-in Mac user."
    launchctl print "$domain" >/dev/null 2>&1 || fail "Sign in to the Mac first."
    mkdir -p "$config" "$agents"
    [[ -O "$config" && ! -L "$config" && -O "$agents" && ! -L "$agents" ]] ||
        fail "Unsafe configuration or LaunchAgents directory."
    chmod 700 "$config"
    lock="$config/.$label.lock"
    shlock -p "$$" -f "$lock" || fail "Another $1 installer is running. Try again when it finishes."
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
}

cleanup() {
    if [[ -n "$stage" ]]; then
        if $preserve_stage; then
            printf 'Recovery files are in %s\n' "$stage" >&2
        else
            rm -rf -- "$stage"
        fi
    fi
    rm -f -- "$lock"
}

verify_signature() {
    codesign --verify --strict --deep -R "=identifier \"$2\"" -- "$1" >/dev/null 2>&1 &&
        codesign -d -v -- "$1" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null
}

loaded_agent() {
    launchctl print "$domain/$label" 2>/dev/null
}

inspect_agent() {
    local job
    agent_loaded=false
    agent_pid=
    if [[ -e "$plist" || -L "$plist" ]]; then
        if [[ ! -f "$plist" || -L "$plist" || ! -O "$plist" ||
            "$(plutil -extract Label raw -o - "$plist" 2>/dev/null)" != "$label" ||
            "$(plutil -extract ProgramArguments.0 raw -o - "$plist" 2>/dev/null)" != "$1" ]] ||
            plutil -extract Program raw -o - "$plist" >/dev/null 2>&1; then
            fail "An unrelated LaunchAgent already uses $label."
        fi
    fi
    if job=$(loaded_agent); then
        [[ "$(printf '%s\n' "$job" | sed -n 's/^[[:space:]]*program = //p')" == "$1" ]] ||
            fail "An unrelated running job already uses $label."
        [[ -f "$plist" ]] || fail "The running $label is missing its LaunchAgent file."
        agent_loaded=true
        agent_pid=$(printf '%s\n' "$job" | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p')
    fi
}

stop_previous() {
    if loaded_agent >/dev/null; then
        launchctl bootout "$domain/$label"
    fi
}

write_agent() {
    local temp=$2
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
}

start_agent() {
    local temp
    temp=$(mktemp "$agents/.$label.XXXXXX")
    write_agent "$1" "$temp"
    mv -f "$temp" "$plist"
    launchctl bootstrap "$domain" "$plist"
}

activate_install() {
    local destination=$1 executable=$2 replaced=false
    write_agent "$executable" "$stage/agent.plist"
    if [[ -e "$plist" ]]; then
        cp -p "$plist" "$stage/previous.plist"
    fi

    preserve_stage=true
    stop_previous || fail "Could not stop $label."
    if [[ -e "$destination" ]]; then
        mv "$destination" "$stage/previous" || fail "Could not move the previous installation."
    fi
    if mv "$stage/replacement" "$destination"; then
        replaced=true
        if mv -f "$stage/agent.plist" "$plist" && launchctl bootstrap "$domain" "$plist"; then
            if [[ ! -e "$stage/previous" ]]; then
                preserve_stage=false
            fi
            return
        fi
    fi

    stop_previous || fail "Could not stop the updated $label."
    if $replaced; then
        mv "$destination" "$stage/replacement"
    fi
    if [[ -e "$stage/previous" ]]; then
        mv "$stage/previous" "$destination"
    fi
    if [[ -e "$stage/previous.plist" ]]; then
        mv -f "$stage/previous.plist" "$plist"
        if $agent_loaded; then
            launchctl bootstrap "$domain" "$plist" || fail "Could not reload the previous $label."
        fi
    else
        rm -f -- "$plist"
    fi
    preserve_stage=false
    fail "Could not install and start $label."
}

client_preflight() {
    local destination=$1 executable=$2 running
    inspect_agent "$executable"
    if [[ -e "$destination" || -L "$destination" ]]; then
        if [[ ! -d "$destination" || -L "$destination" || ! -O "$destination" ]] ||
            ! verify_signature "$destination" "$bundle"; then
            fail "Another app already uses $destination."
        fi
    fi
    running=$(ps -axww -o uid=,pid=,comm= |
        awk -v uid="$UID" '$1 == uid && $0 ~ /[[:space:]\/]OMLXRemoteMonitor$/ { print $2 }') ||
        fail "Could not check for a running monitor."
    [[ -z "$running" || "$running" == "$agent_pid" ]] ||
        fail "Quit the running oMLX Remote Monitor from the menu bar, then open Install.command again."
}

installed_relay_is_enabled() {
    local label="$bundle.relay" plist
    plist="$agents/$label.plist"
    (inspect_agent "$1"; $agent_loaded) || return 1
    [[ "$(loaded_agent | sed -n 's/^[[:space:]]*path = //p')" == "$plist" ]] || return 1
    launchctl print-disabled "$domain" |
        awk -v key="\"$label\"" '$1 == key && $2 == "=>" && $3 != "enabled" && $3 != "false" { exit 1 }'
}

install_client_app() {
    local source_app=$1
    local applications="$HOME/Applications"
    local destination="$applications/oMLX Remote Monitor.app"
    local executable="$destination/Contents/MacOS/OMLXRemoteMonitor"
    local installed_relay="$HOME/Library/Application Support/oMLX Remote Monitor/omlx-monitor-relay"
    client_preflight "$destination" "$executable"
    verify_signature "$source_app" "$bundle" || fail "Could not verify the signed app."
    if $agent_loaded && diff -qr "$source_app" "$destination" >/dev/null 2>&1; then
        if [[ -z "$agent_pid" ]]; then
            launchctl kickstart "$domain/$label" || fail "Could not start the monitor."
        fi
    else
        mkdir -p "$applications"
        [[ -O "$applications" && ! -L "$applications" ]] || fail "Unsafe Applications directory."
        stage=$(mktemp -d "$applications/.omlx-monitor-install.XXXXXX")
        ditto "$source_app" "$stage/replacement"
        verify_signature "$stage/replacement" "$bundle" || fail "Could not verify the copied app."
        client_preflight "$destination" "$executable"
        activate_install "$destination" "$executable"
    fi
    printf 'oMLX Remote Monitor is installed. Look in the menu bar.\n'
    if [[ -f "$installed_relay" && ! -L "$installed_relay" && -O "$installed_relay" ]] &&
        verify_signature "$installed_relay" "$bundle.relay" &&
        installed_relay_is_enabled "$installed_relay" 2>/dev/null; then
        /bin/bash "$destination/Contents/Resources/scripts/install-relay.sh" --local
    fi
}

check_feed() {
    printf 'Authorization: Bearer %s\n' "$1" |
        curl -q --noproxy '*' --max-time 10 -fsS -H @- "$2" -o /dev/null
}
