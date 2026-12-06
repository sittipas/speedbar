# SpeedBar

<img src="Assets/SpeedBar.png" alt="SpeedBar’s mint speedometer icon" width="112" align="right">

SpeedBar is a native macOS menu bar app for on-demand internet speed tests and quick network diagnostics. It combines a compact dark panel with an animated gauge for download, upload, and ping.

## Features

- Left-click the menu bar icon to open the panel. Right-click or Control-click for the shortcut and quit menu.
- Enable **⌘⌃⇧E** from the menu to open the panel from any app.
- View the active interface, local IP, public IP, default gateway, ISP, approximate IP location, and Cloudflare test server. Copy any displayed IP with one click.
- Network details refresh on connection changes, independently of speed tests.
- See the macOS product version and build number at the bottom of the panel.

## Build and run

Requires **macOS 13 or later** and **Xcode 15 or later** (or the matching Command Line Tools). SpeedBar has no third-party package dependencies.

```sh
git clone https://github.com/sittipas/speedbar.git
cd speedbar
./build-app.sh
open .build/SpeedBar.app
```

Click the speedometer in your menu bar, then click **Run speed test**. The script builds and locally signs the app. To keep it handy, copy `.build/SpeedBar.app` into Applications.

## How it works

**Ping** is the median round-trip time of five small HTTPS requests after a warm-up. **Download and upload** use real transfers with adaptive sample sizes. Each test can transfer up to about 80 MB plus protocol overhead. The results reflect the path to Cloudflare and include HTTP request overhead. Single-request samples can understate the capacity of very fast connections.

**Network information** uses macOS System Configuration to read the primary route, with IPv4 preferred and IPv6 as a fallback. A split VPN can leave the primary interface labeled Wi-Fi or Ethernet. Some tunnels have no separate gateway address.

## Privacy

Opening the panel triggers small HTTPS lookups to IPinfo and Cloudflare. Those services see the public IP used for their requests. SpeedBar uses the replies to show the public IP, ISP, approximate location, and Cloudflare edge. Network changes can trigger the same lookups while the app is running. Bandwidth tests run only on demand. The app keeps its latest readings in memory until it quits.

[Cloudflare measurement endpoints](https://developers.cloudflare.com/network-quality/reference/measurement-endpoints/)
