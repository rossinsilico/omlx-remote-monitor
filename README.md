# oMLX Remote Monitor

Watch [oMLX](https://github.com/jundot/omlx) generate on another Mac. The menu bar shows **47.8 tok/s** during generation, prompt progress during prefill, and the server state between requests. Click for the active model, memory, queue and unload countdown.

<img src="docs/preview.png" width="304" alt="Sample menu showing generation and prefill speed, progress, requests and model memory">

The viewing Mac runs a native Swift app. It needs no model weights, inference runtime, SSH tunnel or oMLX admin key. A small relay on the inference Mac reads the local activity API and shares a filtered snapshot over [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve).

## Install

Use two Macs running macOS 14 or later, signed in to the same tailnet. Enable MagicDNS and HTTPS certificates, and allow the viewing Mac to reach the inference Mac on TCP 8443. Build from source with a current Xcode or Swift command line toolchain. There are no third-party Swift packages.

On **both Macs**, run as the logged-in user.

```sh
git clone https://github.com/rossinsilico/omlx-remote-monitor.git
cd omlx-remote-monitor
./scripts/build.sh
```

### 1. On the inference Mac

Start oMLX with an API key and a local HTTP listener. The relay reads the port and key from `~/.omlx/settings.json`. The file must belong to you with mode `600`. The setup script uses `jq` and the Tailscale CLI, including the CLI inside Tailscale.app.

```sh
./scripts/install-relay.sh
```

The script tests the local relay, creates a private Serve route on 8443 and prints the client setup command. It leaves other ports alone. The new monitoring token is in `~/.config/omlx-remote-monitor/relay.token`. Transfer **only this token** privately to the viewing Mac, for example with a password manager. Keep it out of terminal history, screenshots and Git.

### 2. On the viewing Mac

Use the hostname printed by the relay installer in place of the example. Paste the monitoring token at the hidden prompt.

```sh
./scripts/install-client.sh mini.example.ts.net
```

If you already host the oMLX dashboard at `https://<host>/admin` on port 443, append `--dashboard` to add a shortcut. The button opens your browser without passing the token.

The app starts in the menu bar. Run this check to print one snapshot without opening another window.

```sh
"$HOME/Applications/oMLX Remote Monitor.app/Contents/MacOS/OMLXRemoteMonitor" --check
```

## Reading the meter

- **Idle** means no loaded model is listed. **Ready** means a model is loaded. Monitoring alone does not submit inference requests.
- **PP** shows prompt progress. **tok/s** sums the generation rates oMLX reports across active requests. The displayed model is the first one in the current phase. Memory is the server's model memory, not total system RAM.
- The app polls every second while busy, every two seconds when ready and every five seconds when idle. Short requests can finish between samples. Sleep and Pause suspend polling. A connection error clears old rates and retries with a delay of up to one minute.

## What crosses the network

The relay listens on `127.0.0.1:18082` and accepts authenticated `GET /v1/status` only. It reads `/admin/api/activity` locally and returns the [snapshot fields](Sources/MonitorCore/Snapshot.swift) shown above. Treat model names and usage as private. Prompts, completions, request IDs and oMLX credentials stay off this feed. The monitor has no analytics or history database.

The client stores its host and monitoring token in `~/.config/omlx-remote-monitor/client.json` with mode `600`. Anyone who has the token and network access can read metrics. To rotate the token, replace the contents of the private relay token file with a fresh `openssl rand -hex 32` value and run the client installer again. The relay reads the token on each request.

## Maintenance

Each installer sets up its own per-user LaunchAgent. Both users must be logged in. Quit stops the menu app until the next login or manual launch. Rebuild and rerun the relevant installer to update. Builds are ad hoc signed locally. The activity format was tested with oMLX 0.8.6rc2 and may change between versions.

If setup fails, check `tailscale serve status` on the inference Mac, the tailnet access rules and the two private file permissions. An unauthorized response usually means the monitoring token changed. A server error can mean oMLX is stopped or its settings or activity format changed.

To disable automatic startup, run the following on each Mac with `role=relay` on the inference Mac and `role=client` on the viewing Mac. This keeps the files available for recovery.

```sh
role=client
label="io.github.rossinsilico.omlx-remote-monitor.$role"
launchctl bootout "gui/$(id -u)/$label"
mv -i "$HOME/Library/LaunchAgents/$label.plist" "$HOME/.config/omlx-remote-monitor/"
```

On the inference Mac, confirm 8443 still points to this relay before running `tailscale serve --https=8443 off`. Use `/Applications/Tailscale.app/Contents/MacOS/Tailscale` if the CLI is outside your PATH.

Run tests with `swift test` using full Xcode. The app installs in `~/Applications` and the relay in `~/Library/Application Support/oMLX Remote Monitor`.

Independent community project. [MIT license](LICENSE).
