#!/bin/bash
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh" || exit 1
case "$#:${1:-}" in
    0:) mode=manual ;;
    1:--local) mode=local ;;
    1:--share) mode=share ;;
    *) fail "Usage: ./scripts/install-relay.sh [--local|--share]" ;;
esac

if [[ "$mode" != manual ]]; then
    exec 3>&1 >&2
fi

prepare relay
target=http://127.0.0.1:18082
relay=omlx-monitor-relay
source_relay="$PWD/dist/$relay"
if [[ "$scripts_dir" == */Contents/Resources/scripts ]]; then
    source_relay="${PWD%/Resources}/Helpers/$relay"
fi
verify_signature "$source_relay" "$label" || fail "Could not verify the signed relay. Rebuild the app first."

tailscale_command() {
    # Bound GUI calls as well as commands run in a terminal with no input.
    /usr/bin/perl -e '
        my $pid = fork;
        defined $pid or exit 1;
        if ($pid == 0) { exec @ARGV or exit 1; }
        $SIG{ALRM} = sub { kill "KILL", $pid; waitpid $pid, 0; exit 124; };
        alarm 12;
        waitpid $pid, 0;
        exit ($? == 0 ? 0 : 1);
    ' "$ts" "$@" </dev/null 2>/dev/null
}

share_route_state() {
    local state
    state=$(tailscale_command serve status --json | jq -er --arg addr "$host:8443" --arg url "$target" '
        if type != "object" then "conflict"
        elif any(.AllowFunnel // {} | to_entries[]; (.key | endswith(":8443")) and .value) then "conflict"
        elif any(.Web // {} | keys[]; endswith(":8443") and . != $addr) then "conflict"
        elif .TCP["8443"] == null and .Web[$addr] == null then "free"
        elif .TCP["8443"] == {"HTTPS": true} and .Web[$addr] == {"Handlers": {"/": {"Proxy": $url}}}
        then "ours"
        else "conflict" end' 2>/dev/null) ||
        fail "Could not check Tailscale Serve. Check that Tailscale is running and try again."
    [[ "$state" == free || "$state" == ours ]] || fail "Port 8443 already has another Tailscale service."
    printf '%s\n' "$state"
}

if [[ "$mode" != local ]]; then
    command -v jq >/dev/null || fail "Install jq to check Tailscale routes."
    ts=$(command -v tailscale || true)
    if [[ -z "$ts" ]]; then
        ts=/Applications/Tailscale.app/Contents/MacOS/Tailscale
        [[ -x "$ts" ]] || ts="$HOME$ts"
    fi
    [[ -x "$ts" ]] || fail "Install and sign in to Tailscale first."
    host=$(tailscale_command status --json |
        jq -er 'select(.BackendState == "Running") | .Self.DNSName | rtrimstr(".")' 2>/dev/null) ||
        fail "Could not check Tailscale. Sign in and try again."
    part='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
    [[ "$host" =~ ^$part\.$part\.ts\.net$ ]] || fail "Enable MagicDNS in Tailscale before sharing."
    share_route_state >/dev/null
fi

dir="$HOME/Library/Application Support/oMLX Remote Monitor"
destination="$dir/$relay"
if [[ -e "$dir" || -L "$dir" ]]; then
    [[ -d "$dir" && -O "$dir" && ! -L "$dir" ]] || fail "Unsafe relay installation directory."
fi
inspect_agent "$destination"
if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ ! -f "$destination" || -L "$destination" || ! -O "$destination" ]] ||
        ! verify_signature "$destination" "$label"; then
        fail "Another executable already uses $destination."
    fi
fi
listeners=$(lsof -nP -t -iTCP:18082 -sTCP:LISTEN 2>/dev/null || true)
[[ -z "$listeners" || "$listeners" == "$agent_pid" ]] || fail "Local port 18082 is already in use."

token="$config/relay.token"
if [[ ! -e "$token" && ! -L "$token" ]]; then
    generated=$(openssl rand -hex 32) || fail "Could not generate a relay token."
    (set -C; printf '%s\n' "$generated" > "$token")
    unset generated
fi
[[ -f "$token" && ! -L "$token" && -O "$token" && $(stat -f %Lp "$token") == 600 ]] ||
    fail "Expected a private relay.token with mode 600."
[[ $(<"$token") =~ ^[a-f0-9]{64}$ ]] || fail "Invalid relay.token."

if $agent_loaded && cmp -s "$source_relay" "$destination"; then
    if [[ -z "$agent_pid" ]]; then
        launchctl kickstart "$domain/$label" || fail "Could not start the relay."
    fi
else
    mkdir -p "$dir"
    [[ -O "$dir" && ! -L "$dir" ]] || fail "Unsafe relay installation directory."
    stage=$(mktemp -d "$dir/.relay-install.XXXXXX")
    install -m 700 "$source_relay" "$stage/replacement"
    verify_signature "$stage/replacement" "$label" || fail "Could not verify the copied relay."
    activate_install "$destination" "$destination"
fi

status=
for _ in {1..25}; do
    agent_pid=$(loaded_agent | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' || true)
    listeners=$(lsof -nP -t -iTCP:18082 -sTCP:LISTEN 2>/dev/null || true)
    if [[ -n "$agent_pid" && "$listeners" == "$agent_pid" ]]; then
        status=$(curl -q --noproxy '*' -s -o /dev/null --max-time 1 -w '%{http_code}' "$target/v1/status" || true)
        [[ "$status" == 401 ]] && break
    elif [[ -n "$listeners" && -n "$agent_pid" ]]; then
        fail "Local port 18082 is already in use."
    fi
    sleep 0.2
done
[[ "$status" == 401 ]] || fail "Expected the relay on port 18082 to require authentication."
check_feed "$(<"$token")" "$target/v1/status" 2>/dev/null ||
    fail "Check oMLX is running, its API key is set and ~/.omlx/settings.json has mode 600."

if [[ "$mode" != local ]]; then
    state=$(share_route_state)
    if [[ "$state" == free ]]; then
        tailscale_command serve --bg --https=8443 "$target" >/dev/null ||
            fail "Could not add the private Tailscale route. Check Serve and HTTPS settings."
    fi
    [[ "$(share_route_state)" == ours ]] || fail "Check Tailscale Serve status for port 8443."
    if [[ "$mode" == share ]]; then
        printf '%s\n' "$host" >&3
    else
        printf 'Ready. Run ./scripts/install-client.sh %s on the viewing Mac.\n' "$host"
        printf 'Transfer the contents of %s privately when prompted.\n' "$token"
    fi
fi
