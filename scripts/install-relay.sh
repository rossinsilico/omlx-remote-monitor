#!/bin/bash
source "$(dirname "$0")/common.sh" || exit 1
prepare relay
codesign --verify --strict dist/omlx-monitor-relay || fail "Run ./scripts/build.sh first."
command -v jq >/dev/null || fail "Install jq to check Tailscale routes."
ts=$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)
[[ -x "$ts" ]] || fail "Install and sign in to Tailscale first."
host=$("$ts" status --json | jq -er '.Self.DNSName | rtrimstr(".") | select(endswith(".ts.net"))')
target=http://127.0.0.1:18082
route_state() {
    "$ts" serve status --json | jq -er --arg addr "$host:8443" --arg url "$target" '
        if type != "object" or .AllowFunnel[$addr] then "conflict"
        elif .TCP["8443"] == null and .Web[$addr] == null then "free"
        elif .TCP["8443"].HTTPS and .Web[$addr].Handlers == {"/": {"Proxy": $url}} then "ours"
        else "conflict" end'
}
state=$(route_state)
[[ "$state" == free || "$state" == ours ]] || fail "Port 8443 already has another Tailscale service."
if ! launchctl print "$domain/$label" >/dev/null 2>&1 &&
    /usr/sbin/lsof -nP -iTCP:18082 -sTCP:LISTEN >/dev/null; then
    fail "Local port 18082 is already in use."
fi

token="$config/relay.token"
if [[ ! -e "$token" ]]; then
    (set -C; openssl rand -hex 32 > "$token")
fi
[[ -f "$token" && ! -L "$token" && -O "$token" && $(stat -f %Lp "$token") == 600 ]] ||
    fail "Expected a private relay.token with mode 600."
[[ $(<"$token") =~ ^[a-f0-9]{64}$ ]] || fail "Invalid relay.token."

dir="$HOME/Library/Application Support/oMLX Remote Monitor"
mkdir -p "$dir"
stop_previous
install -m 700 dist/omlx-monitor-relay "$dir/"
start_agent "$dir/omlx-monitor-relay"
for _ in {1..25}; do
    status=$(curl -q --noproxy '*' -s -o /dev/null --max-time 1 -w '%{http_code}' "$target/v1/status" || true)
    [[ "$status" == 401 ]] && break
    sleep 0.2
done
[[ "$status" == 401 ]] ||
    fail "Expected the relay on port 18082 to require authentication."
check_feed "$(<"$token")" "$target/v1/status" ||
    fail "Check oMLX is running, its API key is set and ~/.omlx/settings.json has mode 600."

case "$(route_state)" in
    free) "$ts" serve --bg --https=8443 "$target" ;;
    ours) ;;
    *) fail "Cannot safely add the Tailscale route." ;;
esac
[[ $(route_state) == ours ]] || fail "Check Tailscale Serve status for port 8443."
echo "Ready. Run ./scripts/install-client.sh $host on the viewing Mac."
echo "Transfer the contents of $token privately when prompted."
