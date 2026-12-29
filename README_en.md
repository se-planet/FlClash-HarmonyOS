<p align="center"><a href="README.md">简体中文</a> · <strong>English</strong></p>

![FlClash for HarmonyOS showing connection status and live transfer speeds](demo/cover.png)

<p align="center">
  <a href="https://github.com/se-planet/FlClash-HarmonyOS/releases/latest"><b>Download HAP</b></a> · <a href="#installation"><b>Installation</b></a> · <a href="CHANGELOG.md">Changelog</a> · <a href="TESTING.md">Test results</a> · <a href="BUILDING.md">Build from source</a>
</p>

# FlClash for HarmonyOS

An open-source proxy client for HarmonyOS 7. Choose which apps use the VPN, see which rule matched a request, and review subscription changes before applying them. If an update breaks your setup, you can roll back.

This community port of [FlClash](https://github.com/concord-net/FlClash) uses the [Concord](https://github.com/concord-net/concord) core. It is maintained independently by se-planet, with its own releases and feature set. Bring your own trusted configuration. The project provides no servers or subscriptions.

> **Before you download**　HarmonyOS 7 on ARM64 only. The HAP is unsigned. You need a computer and your own developer signing credentials. You cannot install it by tapping the download on your phone.

## Features

**Same number of nodes, same rules?** In the middle screenshot, the subscription still has two nodes, but a third rule has appeared. Open the menu next to the subscription and choose Preview update (预览更新) to catch changes like this before saving.

![Left to right, choosing a node, reviewing a subscription update, and backing up an encrypted library locally or to WebDAV](demo/guide.png)

| Task | How it works |
| --- | --- |
| Route selected apps | Access control determines which apps enter the VPN. Domain and IP rules then determine how each request is routed. Test latency and select nodes within policy groups. |
| Explain a direct connection | Open Requests to inspect the matched rule and policy chain. Test a domain offline to see how a rule would apply. |
| Check what is running | Compare the saved configuration with the active version. Review changes to node settings, groups and rules before updating, or restore a previous version. |
| Understand traffic usage | Compare direct and proxied traffic by day, week or month. History by app, domain and node is off by default. When enabled, it is encrypted locally and kept for 30 days. Some traffic may remain unattributed. |
| Recover or migrate profiles | Extract a single profile from a local backup without copying its subscription URL. For migration, export an encrypted library to a local file or WebDAV. **Restoring a library replaces the current one.** Store the passphrase separately. |

**On the HarmonyOS home screen**　Long-press the app icon to add a profile. The service widget shows the last confirmed connection status and time. Tap it to check again. You can move the bottom bar to either side for one-handed use. The foldable layout keeps controls clear of the crease.

<details>
<summary>Watch a 25-second offline demo</summary>

[Download the repository ZIP](https://github.com/se-planet/FlClash-HarmonyOS/archive/refs/heads/main.zip), extract it and open <code>demo/index.html</code> in a browser. Pause or step through five screens captured with sample data on an emulator. The demo and linked guides are in Chinese.

</details>

## Installation

1. **Prepare your device.** You need a Huawei developer account, a valid debug certificate, a matching profile that includes your device, and a USB data cable. For upgrades, export an encrypted backup first, disconnect the VPN and keep the original signing identity.
2. **Verify the download.** On your computer, open [Releases](https://github.com/se-planet/FlClash-HarmonyOS/releases/latest). Under **Assets**, download the file ending in `arm64-unsigned.hap` and its matching `SHA256SUMS` file. Compare the HAP’s SHA-256 digest with the published value before signing. Stop if they differ.
3. **Sign and install.** Enable USB debugging and authorize only a trusted computer. Sign the HAP for your device using your own credentials and install the signed copy. Confirm the bundle ID is `cn.seplanet.flclash`. When upgrading, install over the existing app. If prompted to uninstall, cancel to protect your data. See the [step-by-step guide in Chinese](INSTALL.md).

## First connection

1. Open Profiles (配置) and tap **＋**. Scan a QR code, paste a subscription URL, choose a file or enter YAML. Review the nodes and rules before saving. To explore without a subscription, select Preview offline example (预览离线示例).
2. Under Proxies (代理), expand a group, test latency and choose a node. On the dashboard, select Rule (规则), tap Connect VPN (连接 VPN) and approve the system prompt.
3. Make a request from the app you want to test. Open Tools → Requests (工具 → 请求) to check its route. After editing the app list in Access control (访问控制), save and reconnect.

**Connection safety**　Skipping certificate verification prevents the client from confirming the server’s identity. If a batch update encounters such nodes, the existing profile stays in place for individual review. Traffic may use the system network directly during network changes or after the VPN disconnects. [Full disclaimer in Chinese](DISCLAIMER.md)

## Testing and feedback

[Version 0.9.6.8](https://github.com/se-planet/FlClash-HarmonyOS/releases/tag/v0.9.6.8) passed build comparisons and automated tests. Its bundled DB-IP country database may change some GEOIP matches. The Mate 80 device results cover **0.9.6.7**. Device signing, installation and live connectivity have yet to be retested for 0.9.6.8. [Test coverage](TESTING.md)

We welcome device compatibility reports, rule tests and documentation fixes. When [opening an issue](https://github.com/se-planet/FlClash-HarmonyOS/issues), include your device model, OS and app versions, and steps to reproduce. Redact device identifiers, nodes, domains and IP addresses. Never attach real profiles, subscriptions, backups or signing files.

[ArkUI and VPN extension](ohos/entry/src/main/ets) · [Rust host](tools/harmony/host) · [Third-party notices](ohos/OPEN_SOURCE.md) · [GPL-3.0](LICENSE) · [IP Geolocation by DB-IP](https://db-ip.com/)
