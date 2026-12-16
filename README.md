<p align="center"><img src="Resources/AppIcon.svg" width="108" height="108" alt="Penguin with a blue waveform"></p>
<h1 align="center">oMLX Remote Monitor</h1>
<p align="center">Watch oMLX read, generate and return to Ready from either Mac.</p>

<p align="center">
  <img src="docs/preview.png" width="320" alt="Live prompt and generation speeds with a Last run button">
  <img src="docs/last-run.png" width="320" alt="Last run with average generation speed, prefill speed and a Now button">
</p>

Use the same lightweight Swift app on the Mac running [oMLX](https://github.com/jundot/omlx) and on any other Mac in your tailnet. The viewing Mac needs no model weights, inference runtime, admin key or SSH tunnel.

The menu bar follows each request. **PP 64%** means oMLX has read 64% of the prompt. During generation, the waveform shows the current speed in tokens per second. The checkmark and **Ready** return when the model is waiting for the next request. **Idle** means no model is loaded.

Hover for the last run’s prompt processing (PP) speed and average token generation (TG) speed. Click for the model, queue, memory and unload countdown. Choose **‹ Last run** to revisit those speeds, even during a new request. **Now ›** returns to the live view.

## One installer, either Mac

Use macOS 14 or later with current Xcode or the Swift command line tools. The installer builds and signs the app locally. No third-party Swift packages are required.

[Download the source](https://github.com/rossinsilico/omlx-remote-monitor/archive/refs/heads/main.zip), unzip it and open **Install.command** on each Mac. You can also install from Terminal.

```sh
git clone https://github.com/rossinsilico/omlx-remote-monitor.git
cd omlx-remote-monitor
./Install.command
```

1. **On the Mac running oMLX**, start oMLX with an API key and local HTTP listener. Open the monitor and select **Monitor this Mac**. The app automatically recognizes an existing relay. Local viewing works without Tailscale.
2. **To share**, sign in to the same tailnet on both Macs. In the monitor on the first Mac, click the gear and choose **Enable sharing & copy code**. This uses [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) on private HTTPS port 8443. Enable MagicDNS and HTTPS certificates and allow the viewing Mac to reach that port. The sharing step uses the Tailscale CLI and `jq`.
3. **On the other Mac**, paste the code under **Another Mac** and click **Connect**. Transfer it privately. The code is reusable and grants read-only metrics access to anyone who can reach the service. Keep it out of screenshots, logs and Git.

If you prefer one speed display, turn off **Live Activity** in **oMLX → Appearance → Menu Bar Items**. The original oMLX penguin still opens the server controls.

## What the numbers mean

- **Live** adds up active request rates. An em dash means the server didn’t report a rate. The app samples about once a second while a model is loaded and once every five seconds when idle.
- **Last run** shows generation tokens divided by generation time, excluding prefill. When only live samples are available, the card labels the average as estimated. The relay uses the latest cumulative token count and elapsed generation time, or the mean of valid speed samples if counters are missing. PP is the last measured prefill speed when a completed rate is unavailable.
- oMLX can finish between polls. When usage history is enabled, the relay can recover an isolated completion by comparing counters. It skips ambiguous batches and overlapping requests. Very short requests can still be missed.
- Pausing or sleeping suspends polling. The monitor never submits inference requests or loads models.

## Privacy and maintenance

The relay listens on `127.0.0.1:18082`. It uses the port and admin key in the local user’s `~/.omlx/settings.json` (mode `600`) for read-only activity and usage queries. Its only route is authenticated `GET /v1/status`. The [snapshot](Sources/MonitorCore/Snapshot.swift) includes model names and operating metrics. Prompts, responses, request IDs and the admin key stay off the feed.

The monitor stores private files under `~/.config/omlx-remote-monitor/`. The host keeps `relay.token` and a single `last-run.json` with the model name, speeds and estimate flag. The viewing Mac stores its connection in `client.json`. To revoke pairing codes, replace the contents of the private relay token file with a fresh `openssl rand -hex 32` value, refresh the host app and pair again.

The viewer lives in `~/Applications` and the relay in `~/Library/Application Support/oMLX Remote Monitor`. Both start at user login. Quit stops the viewer until you reopen it or sign in again. To upgrade, run the new **Install.command** on both Macs. Existing pairings are preserved. Tested with oMLX 0.8.6rc2.

<details>
<summary>Command-line setup, checks and disabling startup</summary>

For a headless setup in a logged-in Mac session, run `./scripts/build.sh`, then `./scripts/install-relay.sh` on the host. On the other Mac, build and run `./scripts/install-client.sh mini.example.ts.net` with the hostname printed by the relay installer. Paste the raw monitoring token at the hidden prompt. Append `--dashboard` only if the oMLX dashboard is already served at `https://<host>/admin` on port 443.

Run this check on either Mac to print one snapshot. Run `swift test` with full Xcode for the test suite.

```sh
"$HOME/Applications/oMLX Remote Monitor.app/Contents/MacOS/OMLXRemoteMonitor" --check
```

If setup fails, check the file permissions, server status, tailnet access rules and `tailscale serve status`. For the Mac app’s bundled CLI, use `/Applications/Tailscale.app/Contents/MacOS/Tailscale`.

To disable automatic startup, run this for `client` on each viewer and `relay` on the host as needed. The files remain available for recovery.

```sh
role=client
label="io.github.rossinsilico.omlx-remote-monitor.$role"
launchctl bootout "gui/$(id -u)/$label"
mv -i "$HOME/Library/LaunchAgents/$label.plist" "$HOME/.config/omlx-remote-monitor/"
```

Confirm port 8443 still points to this relay before disabling its route with `tailscale serve --https=8443 off`.

</details>

Independent community project · [MIT license](LICENSE).
