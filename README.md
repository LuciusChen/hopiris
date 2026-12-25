# Hopiris

A native macOS menu bar companion for sing-box with experimental Mihomo support. See which app opened a connection, which outbound handled it, and whether your Tailscale peer is reachable directly or through a DERP relay.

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

In **Settings → Clash API**, enter the controller address and API secret, then click **Save**. The default is `127.0.0.1:9090`. Upgrading keeps the previous local port and secret. See the [local setup example](README.zh-CN.md#开始使用).

To monitor a remote controller, replace the address with a reachable endpoint such as `192.168.1.2:9090`, `[fd00::2]:9090` or `https://box.example.net`. A bare host and port use HTTP. Use a dedicated secret and an encrypted private network or a WebSocket-capable HTTPS endpoint. Keep the controller off the public internet.

Hopiris connects to one Clash API controller at a time. Secrets are stored in Keychain by scheme, host and port. Changing the address clears the field. Leave it blank when returning to a saved address to reuse that address’s secret. Remote connections can show the source IP when process information is unavailable. The Mac’s Tailscale traffic is excluded, and remote log streaming pauses when the panel closes.

**Mihomo (experimental)** uses the same controller settings. Use the top-level `external-controller` and `secret` values from the Mihomo YAML file. The API port can differ from the proxy port (`mixed-port`). Hopiris recognizes Mihomo from `/configs` and shows **Mihomo** beside the current mode. In Rule mode the overview shows a policy group. Check **Connections** for the outbound used by each request.

If connections show destinations but no app names, check whether sing-box is collecting process information. On macOS, setting `route.find_process` to `true` enables process lookup even without process-based rules. [sing-box route options](https://sing-box.sagernet.org/configuration/route/#find_process)

### Transferring files with Taildrop

On **Tailnet**, click **Send** beside an eligible online device or drag files from Finder onto the Hopiris menu bar icon to open **Tailnet**. Drop them on a device card and confirm the transfer. The device card shows progress and the latest result. Transfers continue with the panel closed. Reopen it to see the same receipt in Overview. Click **Cancel** to stop a transfer or × to dismiss the result. Retrying a batch skips files already confirmed as sent.

With **standalone Tailscale**, **Receive Files…** shows the waiting count beside this Mac. The button hides when the inbox is empty and stays available if the count cannot be read. Choose a folder and confirm **Receive All** to move completed files out of the inbox. Tailscale renames incoming files if necessary. Click **Finder** on the receipt to select the saved files and dismiss the receipt.

### Built-in Tailscale endpoint

If sing-box 1.14+ already joins your tailnet through a `tailscale` endpoint, Hopiris can read its peers without a separate Tailscale client or local CLI. Keep the Clash API enabled. Add a [sing-box API service](https://sing-box.sagernet.org/configuration/service/api/) to the same instance’s `services` array with its own port and secret. [Local configuration example](README.zh-CN.md#使用-sing-box-内置的-tailnet)

In **Settings → Tailnet source**, choose **sing-box**, enter the API service address and its `secret`, then click **Save**. Keep the Tailscale `auth_key` in sing-box. If you have multiple Tailscale endpoints, enter the desired `tag`. Hopiris stores this API secret separately in Keychain, subscribes only while the panel is open, and probes from the selected endpoint. Peer traffic is never added to the menu bar total in this mode. The API does not report subnet routes.

When the endpoint supports **Taildrop**, outgoing files pass through that endpoint. Open **Inbox** and choose a destination at the top (Downloads by default). **Save to Mac** saves directly there. **Save All** skips unfinished files and copies already saved during this session. Both keep existing files on a name conflict. Choose **Save As** to rename a file or change its location. Hover over **Saved** to see the path, or click **Finder** to reveal the latest copy. After saving, the file row shows the result. Leaving the inbox won’t repeat it in Overview. Originals stay in the inbox until you confirm deletion.

## In the menu bar

- **Traffic** shows upload above download, averaged over three seconds. The default counts traffic handled by the active controller. Independent Tailscale peer traffic is shown separately. Enabling the combined estimate marks the menu bar reading with ≈.
  Each direction shows `0 K` at zero and `<1 K` for traffic below 1 KB/s. Hover over the icon to see the rate in bytes per second at low speeds.
- **Outbounds** shows the current mode and the chain from selector to node. Switch modes supported by your controller, pick a node in a manual selector, or test latency. Automatic groups show the selection reported by the controller. A single outbound gets a full-width latency readout. With Tailscale, the peer card can show the route, subnet and a copyable IP. Direct and Global modes collapse the secondary outbound.
- **Connections** shows recent destinations, applications when reported by the controller, and matched routing rules. Warnings and errors come from the controller log stream. The Alerts filter counts the latest 100 warning and error entries, including repeated messages.
- **Tailnet** uses the standalone Tailscale client by default. Choose **Off** under **Tailnet source** and save to hide it and stop sampling. Probe a peer to see the transport and latency, including the relay region when available.
- **Copy proxy env** copies shell exports for your local HTTP, mixed, or SOCKS inbound. This action is disabled for remote controllers.

<img src="Artwork/adaptive-outbounds.png" width="760" alt="Native light and dark overview cards for four configurations: a single outbound, an outbound with Tailscale, two outbounds, and both outbounds with Tailscale. Sample data.">

The interface follows the system appearance and preferred language (English, Simplified Chinese, or Traditional Chinese).

## Checks

Run `./Tests/check.sh` on macOS to check the panel in all three languages and exercise the Taildrop upload over a local WebSocket. No Tailnet account is needed.

## Building a disk image

Run `./package-dmg.sh` to create a DMG for your Mac’s architecture under `build/`. The default build is signed locally for testing. To create a signed and notarized distribution build, pass `--release` with an existing Developer ID Application identity and a notarytool keychain profile.

## License

Hopiris is licensed under GPL-3.0-or-later. The menu bar glyph is adapted from SagerNet’s sing-box for Apple. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
