import CryptoKit
import Foundation
import Testing
@testable import PassageCore

/// Runs the real rules with every way out leading to a small local server, and tells which one was taken.
final class RouteProbe {
    let core: Core
    private let port: Int
    private let metricsPort: Int
    private var last: [String: Usage] = [:]
    private let web: TinyWeb

    init(_ paths: Paths, _ routing: Routing) async throws {
        web = try await TinyWeb()
        let ports = Ports.free(2)
        let nobody = Server(kind: .trojan, name: "", address: "127.0.0.1", port: 1, secret: "x")
        var config = XrayConfig.main(server: nobody, routing: routing, rules: paths.ruleData(region: routing.region), port: ports[0], metricsPort: ports[1])
        let target = "127.0.0.1:\(web.port)"
        config["outbounds"] = (config["outbounds"] as! [[String: Any]]).map {
            ["tag": $0["tag"]!, "protocol": "freedom",
             "settings": ["redirect": target, "finalRules": [["action": "allow"]]] as [String: Any]]
        }
        // Without this, unknown names would be looked up through the server that isn't there.
        var rules = config["routing"] as! [String: Any]
        rules["domainStrategy"] = "AsIs"
        config["routing"] = rules
        core = try Core(paths: paths, config: config)
        try await core.waitUntilReady(port: ports[0])
        port = ports[0]
        metricsPort = ports[1]
    }
    deinit { core.stop() }

    func isDirect(_ host: String) async -> Bool? { await tag(host)?.hasPrefix("direct") }

    /// Uses curl, because macOS turns plain requests to many well-known sites into HTTPS.
    func tag(_ host: String) async -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/curl")
        p.arguments = ["-q", "-s", "-m", "5", "--noproxy", "", "-x", "http://127.0.0.1:\(port)", "-o", "/dev/null", "-w", "%{http_code}", "http://\(host)/"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return nil }
        let code = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard code == "204", let now = await Core.counters(metricsPort: metricsPort) else { return nil }
        defer { last = now }
        return now.first { $0.value.total > (last[$0.key]?.total ?? 0) }?.key
    }
}

@Suite(.enabled(if: LocalServer.bin != nil, "needs an Xray core"))
struct RoutingTests {
    static let direct = [
        "apple.com", "gateway.icloud.com", "is1-ssl.mzstatic.com", "swcdn.apple.com", "17.253.144.10",
        "login.microsoftonline.com", "download.windowsupdate.com",
        "audio-ak-spotify-com.akamaized.net", "heads-fa.scdn.co", "audio-fa.scdn.co", "audio-cf.spotifycdn.com",
        "store.steampowered.com", "cache1-hkg1.steamcontent.com", "www.paypal.com", "ieeexplore.ieee.org", "kp.m-team.cc", "www.baidu.com", "192.168.1.1",
    ]
    static let server = [
        "accounts.spotify.com", "api.spotify.com", "i.scdn.co", "www.google.com", "fonts.gstatic.com", "scholar.google.com",
        "github.com", "www.bing.com", "steamcommunity.com", "audio-fa.scdn.co.example.com", "example.com",
    ]

    @Test func servicesTakeTheirOwnLine() async throws {
        var r = Routing()
        r.region = "CN"
        let probe = try await RouteProbe(try LocalServer.paths(), r)
        for host in Self.direct { #expect(await probe.isDirect(host) == true, "\(host)") }
        for host in Self.server { #expect(await probe.isDirect(host) == false, "\(host)") }
    }

    @Test func movedServicesAndOwnSitesWin() async throws {
        var r = Routing()
        r.region = "CN"
        r.rules = [SiteRule(domain: "tv.apple.com", viaServer: true), SiteRule(domain: "api.spotify.com", viaServer: false)]
        r.move(Service.all.first { $0.id == "microsoft" }!)
        r.move(Service.all.first { $0.id == "google" }!)
        let probe = try await RouteProbe(try LocalServer.paths(), r)
        for (host, direct) in ["tv.apple.com": false, "www.apple.com": true, "api.spotify.com": true, "www.microsoft.com": false, "www.google.com": true] {
            #expect(await probe.isDirect(host) == direct, "\(host)")
        }
        // Everything through the server leaves only the home network direct.
        r.smart = false
        let all = try await RouteProbe(try LocalServer.paths(), r)
        for (host, direct) in ["www.apple.com": false, "www.baidu.com": false, "192.168.1.1": true] {
            #expect(await all.isDirect(host) == direct, "\(host)")
        }
    }

    @Test func servicesWorkWithoutLists() async throws {
        let shared = try LocalServer.paths()
        let paths = Paths(home: FileManager.default.temporaryDirectory.appending(path: "passage-test-" + UUID().uuidString))
        try FileManager.default.createDirectory(at: paths.bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: paths.core, withDestinationURL: shared.core)
        var r = Routing()
        r.region = "CN"
        let probe = try await RouteProbe(paths, r)
        #expect(await probe.isDirect("www.apple.com") == true)
        #expect(await probe.isDirect("example.com") == false)
    }

    @Test func namesTheTraffic() async throws {
        var r = Routing()
        r.region = "CN"
        r.rules = [SiteRule(domain: "music.apple.com", viaServer: true), SiteRule(domain: "example.org", viaServer: false)]
        let probe = try await RouteProbe(try LocalServer.paths(), r)
        for (host, tag) in [
            "audio-fa.scdn.co": "direct:spotify", "api.spotify.com": "proxy:spotify", "rr1---sn-abc.googlevideo.com": "proxy:youtube",
            "www.google.com": "proxy:google", "www.netflix.com": "proxy:netflix", "149.154.167.50": "proxy:telegram", "chatgpt.com": "proxy:chatgpt", "api.anthropic.com": "proxy:claude", "www.perplexity.ai": "proxy:ai-other",
            "api.github.com": "proxy:github", "files.pythonhosted.org": "proxy:downloads", "registry.npmjs.org": "proxy:downloads", "www.apple.com": "direct:apple", "music.apple.com": "proxy:apple", "www.baidu.com": "direct:country-cn",
            "192.168.1.1": "direct:home", "example.org": "direct", "example.com": "proxy",
        ] { #expect(await probe.tag(host) == tag, "\(host)") }
        r.smart = false
        let all = try await RouteProbe(try LocalServer.paths(), r)
        for (host, tag) in ["audio-fa.scdn.co": "proxy:spotify", "www.apple.com": "proxy:apple", "www.baidu.com": "proxy"] {
            #expect(await all.tag(host) == tag, "\(host)")
        }
    }

    @Test func opensFilesFromEarlierVersions() throws {
        let old = #"{"rules":[{"domain":"github.com","viaServer":true}],"smart":true,"region":"CN","regionDirect":false,"restViaServer":true}"#
        var r = try JSONDecoder().decode(Routing.self, from: Data(old.utf8))
        #expect(r.region == "CN" && !r.regionDirect && r.rules.count == 1 && r.movedServices.isEmpty)
        r.move(Service.all[1])
        #expect(try JSONDecoder().decode(Routing.self, from: JSONEncoder().encode(r)) == r)
    }

    // MARK: Updating the lists

    /// A data folder with its own copy of the lists, since these tests replace them.
    private func ownLists() throws -> Paths {
        let shared = try LocalServer.paths()
        let paths = Paths(home: FileManager.default.temporaryDirectory.appending(path: "passage-test-" + UUID().uuidString))
        try FileManager.default.createDirectory(at: paths.bin, withIntermediateDirectories: true)
        for name in ["xray"] + RuleLists.files {
            try FileManager.default.copyItem(at: shared.bin.appending(path: name).resolvingSymlinksInPath(), to: paths.bin.appending(path: name))
        }
        return paths
    }

    private func source(_ lists: [String: Data], sum: String? = nil) async throws -> (web: TinyWeb, url: URL) {
        var files: [String: Data] = [:]
        for (name, data) in lists {
            let real = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            files["/" + name] = data
            files["/" + name + ".sha256sum"] = Data("\(sum ?? real)  \(name)\n".utf8)
        }
        let web = try await TinyWeb(files: files)
        return (web, URL(string: "http://127.0.0.1:\(web.port)/")!)
    }

    @Test func updatesOnlyToListsThatWork() async throws {
        let paths = try ownLists(), site = paths.bin.appending(path: "geosite.dat")
        let oldSite = try Data(contentsOf: site), ip = try Data(contentsOf: paths.bin.appending(path: "geoip.dat"))
        var r = Routing()
        r.region = "CN"
        // One more category, NEW, holding the domain new.example.
        let entry = Data([0x0A, 3]) + Data("NEW".utf8) + Data([0x12, 15, 0x08, 2, 0x12, 11]) + Data("new.example".utf8)
        let newSite = oldSite + Data([0x0A, UInt8(entry.count)]) + entry

        let wrongSum = try await source(["geosite.dat": newSite, "geoip.dat": ip], sum: String(repeating: "0", count: 64))
        let broken = try await source(["geosite.dat": oldSite.prefix(oldSite.count / 2) + Data(repeating: 0xFF, count: 5000), "geoip.dat": ip])
        let lacking = try await source(["geosite.dat": Data([0x0A, UInt8(entry.count)]) + entry, "geoip.dat": ip])
        for bad in [wrongSum, broken, lacking] {
            await #expect(throws: PassageError.self) { try await RuleLists.update(paths, routing: r, port: nil, sources: [bad.url]) }
            #expect(try Data(contentsOf: site) == oldSite)
            #expect(!FileManager.default.fileExists(atPath: paths.newLists.path))
        }

        let good = try await source(["geosite.dat": newSite, "geoip.dat": ip])
        #expect(try await RuleLists.update(paths, routing: r, port: nil, sources: [wrongSum.url, good.url]))
        #expect(try Data(contentsOf: site) == newSite)
        #expect(try Data(contentsOf: paths.bin.appending(path: "geoip.dat")) == ip)
        #expect(try #require(RuleLists.date(paths)).timeIntervalSinceNow > -60)
        #expect(try await !RuleLists.update(paths, routing: r, port: nil, sources: [good.url]), "already current")
    }

    @Test func downloadsMissingLists() async throws {
        let paths = try ownLists(), names = RuleLists.files
        let lists = try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: paths.bin.appending(path: $0))) })
        for n in names { try FileManager.default.removeItem(at: paths.bin.appending(path: n)) }
        #expect(RuleLists.date(paths) == nil)
        let good = try await source(lists)
        #expect(try await RuleLists.update(paths, routing: Routing(), port: nil, sources: [good.url]))
        #expect(RuleLists.date(paths) != nil)
    }

    @Test @MainActor func updatesOldListsByItself() async throws {
        let paths = try ownLists(), site = paths.bin.appending(path: "geosite.dat")
        let same = try await source(Dictionary(uniqueKeysWithValues: RuleLists.files.map { ($0, try Data(contentsOf: paths.bin.appending(path: $0))) }))
        func model() -> AppModel { AppModel(paths: paths, changesSystemProxy: false, listSources: [same.url]) }
        let week: TimeInterval = 7 * 86400

        try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: paths.bin.appending(path: "geoip.dat").path)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-week + 3600)], ofItemAtPath: site.path)
        let fresh = model()
        await fresh.updateLists(olderThan: week)
        #expect(fresh.events.isEmpty)

        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-week - 3600)], ofItemAtPath: site.path)
        let old = model()
        await old.updateLists(olderThan: week)
        #expect(old.events.map(\.text) == ["The site lists are already up to date."])
        #expect(try #require(old.listsUpdated).timeIntervalSinceNow > -60 && old.problem == nil)
    }

    /// Fetches the published lists: PASSAGE_TEST_LISTS=1 swift test --filter publishedLists
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PASSAGE_TEST_LISTS"] != nil))
    func publishedLists() async throws {
        let paths = try ownLists()
        var r = Routing()
        r.region = "CN"
        #expect(try await RuleLists.update(paths, routing: r, port: nil))
        let data = paths.ruleData(region: "CN")
        #expect(Set(Service.all.flatMap(\.lists)).isSubset(of: data.sites), "a list was renamed")
        let probe = try await RouteProbe(paths, r)
        for host in Self.direct { #expect(await probe.isDirect(host) == true, "\(host)") }
        for host in Self.server { #expect(await probe.isDirect(host) == false, "\(host)") }
    }
}
