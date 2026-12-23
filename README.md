# Passage

A menu bar app for macOS that shows how good your proxy connection is, and how much of your traffic allowance is left. It uses the [Xray](https://github.com/XTLS/Xray-core) core.

- **Pulse icon**: six bars for the last six checks. Taller is better, and a dot is a failed check.
- **Honest status**: "connected" only appears after a real page has loaded through the server.
- **Traffic**: counted per server, with the allowance your provider reports or a limit you set.
- **Sites**: choose what goes through the server and what goes direct.
- **Servers**: VLESS, VMess, Trojan, Shadowsocks and Hysteria2 links, subscriptions, and import from v2rayN.

## Build

You need macOS 26 or later and Xcode 26 or later.

```bash
./scripts/build-app.sh
```

This makes `build/Passage.app`. It is signed for your own Mac only.

## The Xray core

Passage doesn't include Xray. On first use it copies the core from v2rayN if that is installed. Otherwise put `xray`, `geoip.dat` and `geosite.dat` in `~/Library/Application Support/Passage/bin`.

## Your data

Servers are kept in `~/Library/Application Support/Passage`, readable only by your account. They are not encrypted. Your earlier macOS proxy settings are saved before Passage changes them, and put back when you disconnect, quit, or reopen Passage after a crash.

## Test

```bash
swift test
```

The end-to-end tests run a local Xray server and never change your Mac's proxy settings. They are skipped when no core is found.

To try the app without touching the system proxy, set `PASSAGE_NO_SYSTEM_PROXY=1`. Set `PASSAGE_HOME` to use a different data folder.

## Not supported yet

TUN mode (apps that ignore the system proxy), other cores, TUIC, WireGuard and Shadowsocks plugins.
