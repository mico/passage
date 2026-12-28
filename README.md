# Passage

A VPN app for macOS. It connects you through your own servers or a provider's subscription, and lets you choose which sites and services use the VPN and which go direct. Use it from its window or from the menu bar. It runs on the [Xray](https://github.com/XTLS/Xray-core) core.

<p align="center">
  <img src="docs/screenshots/connection.png" width="68%" alt="The Connection page: a good connection through Frankfurt, live speeds on the server and direct lines, and quality over the last hour">
  <img src="docs/screenshots/panel.png" width="29%" alt="The menu bar panel: connection quality, the server in use and the traffic left">
</p>

- **Pulse icon**: six bars for the last six checks. Taller is better, and a dot is a failed check.
- **Honest status**: "connected" only appears after a real page has loaded through the server.
- **Traffic**: how much went through the server and how much went direct, by service and by app, with live speeds. Click a service to see the sites behind it. Also counted per server, with the allowance your provider reports or a limit you set.
- **Sites**: choose what goes through the server and what goes direct, by site, service or country.
- **Servers**: VLESS, VMess, Trojan, Shadowsocks and Hysteria2 links, subscriptions, and import from v2rayN.

| Traffic | Servers | Sites |
| --- | --- | --- |
| ![Traffic by service, through the server and direct](docs/screenshots/traffic.png) | ![Servers with their recent checks, delay and traffic used](docs/screenshots/servers.png) | ![Which services go through the server and which go direct](docs/screenshots/sites.png) |

The servers and figures in these pictures are made up.

## Install

You need macOS 26 or later.

1. Download `Passage.dmg` from the [latest release](https://github.com/mico/passage/releases/latest), open it, and drag Passage to Applications.
2. Open Passage. macOS blocks it the first time, because the app isn't notarized by Apple.
3. Go to System Settings > Privacy & Security, scroll down, and click Open Anyway.

The Xray core and the site lists are included.

## Build

You need macOS 26 or later and Xcode 26 or later.

```bash
./scripts/build-app.sh
```

This downloads the Xray core and the site lists the first time, checks them, and makes `build/Passage.app`. It is signed for your own Mac only. To pack it into `build/Passage.dmg`, run `./scripts/build-dmg.sh` afterwards.

To publish a release, push a version tag. GitHub Actions tests and builds the app, then publishes the disk image:

```bash
git tag v0.1.0 && git push origin v0.1.0
```

## The Xray core

Xray runs from inside the app, so updating Passage also updates Xray. The version is set in `scripts/fetch-core.sh`. The site lists are copied to `~/Library/Application Support/Passage/bin`, where Passage keeps them up to date.

A Passage started with `swift run` has no core inside. It copies the core from v2rayN if that is installed. Otherwise put `xray`, `geoip.dat` and `geosite.dat` in that `bin` folder.

## Smart routing

The first match decides:

1. The home network goes direct.
2. Sites you added follow your choice.
3. Services follow their usual line until you move them. Google and developer downloads (Python, npm, Docker, Homebrew and similar) use the server. Apple, Microsoft, Spotify audio, Steam and game downloads, PayPal, academic journals and private trackers go direct.
4. Sites in your country go direct, then everything else uses the server. You can move both.

Services are defined in `Sources/PassageCore/Service.swift`. Most of them and the countries use the lists from [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat). Passage updates these every week, through the server when connected. New lists must match their checksum and load in Xray before they replace the old ones, and a running connection picks them up within ten minutes. Settings shows their age and has an update button.

## Your data

Servers are kept in `~/Library/Application Support/Passage`, readable only by your account. They are not encrypted. Your earlier macOS proxy settings are saved before Passage changes them, and put back when you disconnect, quit, or reopen Passage after a crash.

Traffic is stored as totals per server and per service, such as YouTube or Apple. Passage doesn't store which sites you visit. The apps and sites on the Traffic page are kept in memory only, and are gone when Passage quits. Their figures come from macOS's `nettop`, so very short connections may be missing.

On Macs that require an administrator password for system-wide settings, Passage asks for it once each time you open it.

## Test

```bash
swift test
```

To also check the published site lists, set `PASSAGE_TEST_LISTS=1`. This downloads about 30 MB.

The end-to-end tests run a local Xray server and never change your Mac's proxy settings. They use the core from v2rayN, and are skipped when there is none. To test with the core that ships in the app, run `./scripts/fetch-core.sh` and set `PASSAGE_TEST_CORE="$PWD/.build/core"`.

To try the app without touching the system proxy, set `PASSAGE_NO_SYSTEM_PROXY=1`. Set `PASSAGE_HOME` to use a different data folder.

## Not supported yet

TUN mode (apps that ignore the system proxy), other cores, TUIC, WireGuard and Shadowsocks plugins.

## Licenses

Xray and the site lists have their own licenses, which are in [licenses](licenses/README.md) and inside the app. `geoip.dat` includes GeoLite2 data created by [MaxMind](https://www.maxmind.com).
