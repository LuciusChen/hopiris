# Hopiris

A native macOS menu bar companion for sing-box. See which app opened a connection, which outbound handled it, and whether your Tailscale peer is reachable directly or through a DERP relay.

[简体中文](README.zh-CN.md)

<p>
  <img src="Artwork/overview-en.png" width="370" alt="Overview with outbound nodes, live traffic and recent connections (sample data)">
  <img src="Artwork/tailnet-en.png" width="370" alt="Tailnet with a selected subnet router, its last measured DERP relay and latency, and a second online peer (sample data)">
</p>

## Getting started

Build on a Mac with Xcode or the Command Line Tools installed. Hopiris runs on macOS 13 or later.

For an Xcode build or archive, open `Hopiris.xcodeproj` and select the `Hopiris` scheme.

```sh
git clone https://github.com/LuciusChen/hopiris.git
cd hopiris
./build.sh
open build/Hopiris.app
```

Start your sing-box client, click the menu bar icon, and open **Settings**. Enter the port and secret of your local Clash API controller. Hopiris defaults to `127.0.0.1:9090` and stores the secret in the macOS login keychain. If you already use a Clash dashboard, use the same local controller. For a configuration example, see the [setup guide](README.zh-CN.md#开始使用).

If connections show destinations but no app names, check whether sing-box is collecting process information. On macOS, setting `route.find_process` to `true` enables process lookup even without process-based rules. [sing-box route options](https://sing-box.sagernet.org/configuration/route/#find_process)

## In the menu bar

- **Traffic** shows upload above download, averaged over three seconds. The default counts traffic handled by sing-box. Independent Tailscale peer traffic is shown separately. Enabling the combined estimate marks the menu bar reading with ≈.
  Each direction shows `0 K` at zero and `<1 K` for traffic below 1 KB/s. Hover over the icon to see the rate in bytes per second at low speeds.
- **Outbounds** shows the current mode and the chain from selector to node. Switch modes supported by your controller, pick a node in a manual selector, or test latency. Automatic groups show the node selected by sing-box. A single outbound gets a full-width latency readout. With Tailscale, the peer card can show the route, subnet and a copyable IP. Direct and Global modes collapse the secondary outbound.
- **Connections** shows recent destinations, applications when reported by the controller, and matched routing rules. Warnings and errors come from the controller log stream. The Alerts filter counts the latest 100 warning and error entries, including repeated messages.
- **Tailnet** appears when Hopiris detects a standalone Tailscale client. Turn off automatic detection in Settings to hide it and stop sampling. Probe a peer to see the transport and latency, including the relay region when available.
- **Copy proxy env** copies shell exports for your local HTTP, mixed, or SOCKS inbound.

<img src="Artwork/adaptive-outbounds.png" width="760" alt="Native light and dark overview cards for four configurations: a single outbound, an outbound with Tailscale, two outbounds, and both outbounds with Tailscale. Sample data.">

The interface follows the system appearance and preferred language (English, Simplified Chinese, or Traditional Chinese).

## Building a disk image

Run `./package-dmg.sh` to create a DMG for your Mac’s architecture under `build/`. The default build is signed locally for testing. To create a signed and notarized distribution build, pass `--release` with an existing Developer ID Application identity and a notarytool keychain profile.

## License

Hopiris is licensed under GPL-3.0-or-later. The menu bar glyph is adapted from SagerNet’s sing-box for Apple. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
