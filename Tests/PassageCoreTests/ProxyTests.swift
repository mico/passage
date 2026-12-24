import Foundation
import Testing
@testable import PassageCore

/// Stands in for /usr/sbin/networksetup, so tests never touch this Mac's settings.
final class FakeMac: @unchecked Sendable {
    let lock = NSLock()
    var proxies: [String: [String: (on: Bool, host: String, port: String)]] = [:]
    var bypass: [String: [String]] = [:]
    var auto: [String: (url: String, on: Bool)] = [:]
    var failOn: String?
    let names = ["Wi-Fi", "USB LAN"]

    init() {
        for n in names {
            proxies[n] = ["web": (false, "", "0"), "secureweb": (false, "", "0"), "socksfirewall": (false, "", "0")]
            bypass[n] = []
            auto[n] = ("(null)", false)
        }
    }

    func run(_ a: [String]) throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let failOn, a.contains(failOn), a[0].hasPrefix("-setweb") { throw PassageError("not allowed") }
        if a[0] == "-listallnetworkservices" { return "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\nUSB LAN\n*Old VPN\n" }
        let n = a[1]
        guard proxies[n] != nil else { throw PassageError("unknown service \(n)") }
        for kind in ["web", "secureweb", "socksfirewall"] {
            if a[0] == "-get\(kind)proxy" {
                let p = proxies[n]![kind]!
                return "Enabled: \(p.on ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\nAuthenticated Proxy Enabled: 0\n"
            }
            if a[0] == "-set\(kind)proxy" { proxies[n]![kind]! = (true, a[2], a[3]); return "" }
            if a[0] == "-set\(kind)proxystate" { proxies[n]![kind]!.on = a[2] == "on"; return "" }
        }
        switch a[0] {
        case "-getautoproxyurl": return "URL: \(auto[n]!.url)\nEnabled: \(auto[n]!.on ? "Yes" : "No")\n"
        case "-setautoproxyurl": auto[n]! = (a[2], true)
        case "-setautoproxystate": auto[n]!.on = a[2] == "on"
        case "-getproxyautodiscovery": return "Auto Proxy Discovery: Off\n"
        case "-setproxyautodiscovery": break
        case "-getproxybypassdomains":
            return bypass[n]!.isEmpty ? "There aren't any bypass domains set on \(n).\n" : bypass[n]!.joined(separator: "\n") + "\n"
        case "-setproxybypassdomains": bypass[n] = a[2] == "Empty" ? [] : Array(a[2...])
        default: throw PassageError("unexpected \(a[0])")
        }
        return ""
    }

    func set(_ n: String, _ host: String, _ port: String) {
        for k in ["web", "secureweb", "socksfirewall"] { proxies[n]![k]! = (true, host, port) }
    }
    func web(_ n: String) -> String { let p = proxies[n]!["web"]!; return "\(p.on) \(p.host):\(p.port)" }
}

@Suite struct ProxyTests {
    func make(_ mac: FakeMac, listening: Bool = true) -> SystemProxy {
        SystemProxy(file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), run: { try mac.run($0) }, isListening: { _ in listening })
    }

    @Test func putsOtherAppsProxyBack() throws {
        let mac = FakeMac()
        mac.set("Wi-Fi", "127.0.0.1", "7890")
        mac.bypass["Wi-Fi"] = ["example.com"]
        mac.auto["USB LAN"] = ("http://pac.example/x", true)
        let p = make(mac)
        try p.enable(port: 17890)
        #expect(mac.web("Wi-Fi") == "true 127.0.0.1:17890" && mac.web("USB LAN") == "true 127.0.0.1:17890")
        #expect(mac.auto["USB LAN"]!.on == false)
        p.restore()
        #expect(mac.web("Wi-Fi") == "true 127.0.0.1:7890" && mac.bypass["Wi-Fi"] == ["example.com"])
        #expect(mac.web("USB LAN").hasPrefix("false") && mac.auto["USB LAN"]! == ("http://pac.example/x", true))
        #expect(!p.needsRestore)
    }

    @Test func enablingTwiceKeepsTheFirstBackup() throws {
        let mac = FakeMac()
        mac.set("Wi-Fi", "proxy.corp", "8080")
        let p = make(mac)
        try p.enable(port: 1)
        try p.enable(port: 1)
        p.restore()
        #expect(mac.web("Wi-Fi") == "true proxy.corp:8080")
    }

    @Test func leavesLaterChangesAlone() throws {
        let mac = FakeMac(), p = make(mac)
        try p.enable(port: 1)
        mac.set("Wi-Fi", "127.0.0.1", "7890")
        p.restore()
        #expect(mac.web("Wi-Fi") == "true 127.0.0.1:7890" && mac.web("USB LAN").hasPrefix("false"))
    }

    @Test func doesNotRestoreADeadLocalProxy() throws {
        let mac = FakeMac(), p = make(mac, listening: false)
        mac.set("Wi-Fi", "127.0.0.1", "7890")
        try p.enable(port: 1)
        p.restore()
        #expect(mac.web("Wi-Fi") == "false 127.0.0.1:7890")
    }

    @Test func undoesAHalfFinishedChange() throws {
        let mac = FakeMac(), p = make(mac)
        mac.failOn = "USB LAN"
        #expect(throws: PassageError.self) { try p.enable(port: 1) }
        #expect(mac.web("Wi-Fi").hasPrefix("false"))
    }
}

@Suite struct StorageTests {
    @Test func damagedFileIsKept() throws {
        let p = Paths(home: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        try p.prepare()
        try Data("{broken".utf8).write(to: p.data)
        #expect(p.load(AppData.self, from: p.data) == nil)
        let kept = try FileManager.default.contentsOfDirectory(atPath: p.home.path)
        #expect(kept.count == 1 && kept[0].contains("damaged"))
        var d = AppData()
        d.limits["x"] = 5
        try p.save(d, to: p.data)
        #expect(p.load(AppData.self, from: p.data)?.limits["x"] == 5)
        let mode = try FileManager.default.attributesOfItem(atPath: p.data.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Writes made-up servers for looking at the interface: PASSAGE_DEMO=<folder> swift test --filter sampleData
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PASSAGE_DEMO"] != nil)) func sampleData() throws {
        let p = Paths(home: URL(filePath: ProcessInfo.processInfo.environment["PASSAGE_DEMO"]!))
        var d = AppData(), l = Ledger()
        var a = Subscription(name: "Northline", url: "")
        a.reportedUsed = 64_000_000_000; a.reportedTotal = 100_000_000_000; a.expires = .now.addingTimeInterval(9 * 86400); a.updated = .now
        d.subscriptions = [a]
        let gb: [Double] = [41.6, 6.1, 2.1, 0, 12.3]
        for (i, n) in ["Frankfurt", "Amsterdam", "Helsinki", "Warsaw", "My own server"].enumerated() {
            var s = Server(kind: .vless, name: n, address: "127.0.0.1", port: 39401 + i, secret: uuid)
            if i < 4 { s.subscriptionID = a.id } else { d.limits[s.id] = 13_000_000_000 }
            d.servers.append(s)
            l.add(Usage(up: Int64(gb[i] * 1e8), down: Int64(gb[i] * 9e8)), server: s.id)
        }
        for (tag, mb) in ["proxy:youtube": 5200, "proxy:ai": 310, "proxy:github": 940, "proxy:google": 620, "proxy:telegram": 180, "proxy": 760,
                          "direct:apple": 3900, "direct:spotify": 1240, "proxy:spotify": 45, "direct:country-de": 2100, "direct:games": 8300, "direct:microsoft": 260] {
            l.add(Usage(up: Int64(mb) * 50_000, down: Int64(mb) * 950_000), tag: tag)
        }
        d.selected = d.servers[0].id
        d.routing.region = "DE"
        d.routing.rules = [SiteRule(domain: "github.com", viaServer: true), SiteRule(domain: "wikipedia.org", viaServer: true), SiteRule(domain: "apple.com", viaServer: false)]
        try p.save(d, to: p.data)
        try p.save(l, to: p.ledger)
    }
}
