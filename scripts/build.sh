#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun swift build -c release
bin=$(xcrun swift build -c release --show-bin-path)
app="dist/oMLX Remote Monitor.app"
mkdir -p "$app/Contents/MacOS"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 755 "$bin/OMLXRemoteMonitor" "$app/Contents/MacOS/"
install -m 755 "$bin/omlx-monitor-relay" dist/
codesign --force --sign - --identifier io.github.rossinsilico.omlx-remote-monitor.relay dist/omlx-monitor-relay
codesign --force --sign - "$app"
codesign --verify --strict dist/omlx-monitor-relay
codesign --verify --strict "$app"
