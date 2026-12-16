#!/bin/bash
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/scripts/common.sh" || exit 1
prepare client
app="oMLX Remote Monitor.app"
destination="$HOME/Applications/$app"

client_preflight "$destination" "$destination/Contents/MacOS/OMLXRemoteMonitor"
./scripts/build.sh --install
install_client_app "$PWD/.build/Monitor.noindex/$app"
