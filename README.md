# Passage

A menu bar app for macOS that shows how good your proxy connection is, and how much of your traffic allowance is left. It uses the [Xray](https://github.com/XTLS/Xray-core) core.

- **Pulse icon**: six bars for the last six checks. Taller is better, and a dot is a failed check.
- **Honest status**: "connected" only appears after a real page has loaded through the server.
- **Traffic**: how much went through the server and how much went direct, by service and by app, with live speeds. Also counted per server, with the allowance your provider reports or a limit you set.
- **Sites**: choose what goes through the server and what goes direct, by site, service or country.
- **Servers**: VLESS, VMess, Trojan, Shadowsocks and Hysteria2 links, subscriptions, and import from v2rayN.

## Build

You need macOS 26 or later and Xcode 26 or later.

```bash
./scripts/build-app.sh
```

This makes `build/Passage.app`. It is signed for your own Mac only.

## The Xray core

Passage doesn't include Xray. On first use it copies the core from v2rayN if that is installed. Otherwise put `xray`, `geoip.dat` and `geosite.dat` in `~/Library/Application Support/Passage/bin`.

## Smart routing

The first match decides:

1. The home network goes direct.
2. Sites you added follow your choice.
3. Services follow their usual line until you move them. Google and developer downloads (Python, npm, Docker, Homebrew and similar) use the server. Apple, Microsoft, Spotify audio, Steam and game downloads, PayPal, academic journals and private trackers go direct.
4. Sites in your country go direct, then everything else uses the server. You can move both.

Services are defined in `Sources/PassageCore/Service.swift`. Most of them and the countries use the lists from [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat). Passage updates these every week, through the server when connected. New lists must match their checksum and load in Xray before they replace the old ones, and a running connection picks them up within ten minutes. Settings shows their age and has an update button.

## Your data

Servers are kept in `~/Library/Application Support/Passage`, readable only by your account. They are not encrypted. Your earlier macOS proxy settings are saved before Passage changes them, and put back when you disconnect, quit, or reopen Passage after a crash.

Traffic is stored as totals per server and per service, such as YouTube or Apple. Passage doesn't store which sites you visit. The list of apps on the Traffic page is kept in memory only, and is gone when Passage quits. Its figures come from macOS's `nettop`, so very short connections may be missing.

On Macs that require an administrator password for system-wide settings, Passage asks for it once each time you open it.

## Test

```bash
swift test
```

To also check the published site lists, set `PASSAGE_TEST_LISTS=1`. This downloads about 30 MB.

The end-to-end tests run a local Xray server and never change your Mac's proxy settings. They are skipped when no core is found.

To try the app without touching the system proxy, set `PASSAGE_NO_SYSTEM_PROXY=1`. Set `PASSAGE_HOME` to use a different data folder.

## Not supported yet

TUN mode (apps that ignore the system proxy), other cores, TUIC, WireGuard and Shadowsocks plugins.
