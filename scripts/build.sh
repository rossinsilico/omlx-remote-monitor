#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun swift build -c release
bin=$(xcrun swift build -c release --show-bin-path)
app="dist/oMLX Remote Monitor.app"
if [[ ${1:-} == --install ]]; then
    # A source install should leave only one discoverable .app in Spotlight.
    app=".build/Monitor.noindex/oMLX Remote Monitor.app"
fi
mkdir -p dist
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$resources/scripts"
xcrun swift scripts/render-icon.swift
iconutil -c icns .build/Monitor.iconset -o "$resources/AppIcon.icns"
install -m 644 scripts/common.sh scripts/install-relay.sh "$resources/scripts/"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 755 "$bin/OMLXRemoteMonitor" "$app/Contents/MacOS/"
install -m 755 "$bin/omlx-monitor-relay" dist/
codesign --force --sign - --identifier io.github.rossinsilico.omlx-remote-monitor.relay dist/omlx-monitor-relay
install -m 755 dist/omlx-monitor-relay "$app/Contents/Helpers/"
codesign --force --sign - "$app"
codesign --verify --strict dist/omlx-monitor-relay
codesign --verify --deep --strict "$app"
