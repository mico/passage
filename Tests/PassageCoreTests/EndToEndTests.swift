import CryptoKit
import Foundation
import Network
import Testing
@testable import PassageCore

/// Answers every request with 204, or with a body when the path is /bytes/N. Serves only the files when given some.
final class TinyWeb: @unchecked Sendable {
    let port: Int
    private let listener: NWListener
    init(files: [String: Data] = [:]) async throws {
        // The system picks the port and holds it, so tests running side by side can't take it.
        let listener = try NWListener(using: .tcp, on: .any), queue = DispatchQueue(label: "tiny-web")
        listener.newConnectionHandler = { c in
            c.start(queue: queue)
            Self.serve(c, files)
        }
        let (states, out) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { out.yield($0) }
        listener.start(queue: queue)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        self.listener = listener
        port = Int(listener.port!.rawValue)
    }
    static func serve(_ c: NWConnection, _ files: [String: Data]) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            guard let data, error == nil else { return c.cancel() }
            let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var reply = Data("HTTP/1.1 204 No Content\r\n\r\n".utf8)
            if let n = path.components(separatedBy: "/bytes/").dropFirst().first.flatMap({ Int($0) }) {
                reply = Data("HTTP/1.1 200 OK\r\nContent-Length: \(n)\r\n\r\n".utf8) + Data(count: n)
            }
            if !files.isEmpty {
                let file = files[path]
                reply = Data("HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(file?.count ?? 0)\r\n\r\n".utf8) + (file ?? Data())
            }
            c.send(content: reply, completion: .contentProcessed { _ in if done { c.cancel() } else { serve(c, files) } })
        }
    }
    deinit { listener.cancel() }
}

/// A real Xray server on this Mac, one port per protocol. Everything it receives goes to TinyWeb.
final class LocalServer {
    let core: Core
    let servers: [Server]
    let web: TinyWeb
    /// PASSAGE_TEST_CORE names a folder made by scripts/fetch-core.sh. Otherwise v2rayN's core is used.
    static let custom = ProcessInfo.processInfo.environment["PASSAGE_TEST_CORE"].map { URL(filePath: $0) }
    static let bin = (custom.map { [$0] } ?? Paths.v2rayNBins).first { FileManager.default.isExecutableFile(atPath: $0.appending(path: "xray/xray").path) }

    static func paths() throws -> Paths {
        // Shares one copy of the core; everything else is separate per test.
        let shared = Paths(home: FileManager.default.temporaryDirectory.appending(path: custom == nil ? "passage-test-core" : "passage-test-core-custom"))
        lock.lock(); defer { lock.unlock() }
        try shared.installCore(from: bin.map { [$0] } ?? [])
        let p = Paths(home: FileManager.default.temporaryDirectory.appending(path: "passage-test-" + UUID().uuidString))
        try p.prepare()
        try FileManager.default.createSymbolicLink(at: p.bin, withDestinationURL: shared.bin)
        return p
    }
    static let lock = NSLock()

    static func xray(_ paths: Paths, _ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = paths.core
        p.arguments = args
        p.standardOutput = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    init(_ paths: Paths) async throws {
        web = try await TinyWeb()
        let certJSON = try JSONSerialization.jsonObject(with: Data(try Self.xray(paths, ["tls", "cert", "--domain=test.example"]).utf8)) as! [String: Any]
        let pem = (certJSON["certificate"] as! [String]).dropFirst().prefix { !$0.hasPrefix("-----") }.joined()
        let pin = SHA256.hash(data: Data(base64Encoded: pem)!).map { String(format: "%02x", $0) }.joined()
        var keys: [String] = []
        for line in try Self.xray(paths, ["x25519"]).split(separator: "\n") {
            keys.append(line.split(separator: ":").last!.trimmingCharacters(in: .whitespaces))
        }
        let ports = Ports.free(8)
        let tls: [String: Any] = ["certificates": [certJSON]]
        func inbound(_ i: Int, _ proto: String, _ settings: [String: Any], _ stream: [String: Any] = [:]) -> [String: Any] {
            ["listen": "127.0.0.1", "port": ports[i], "protocol": proto, "settings": settings, "streamSettings": stream]
        }
        func server(_ i: Int, _ kind: ServerKind, _ name: String, _ secret: String, _ edit: (inout Server) -> Void = { _ in }) -> Server {
            var s = Server(kind: kind, name: name, address: "127.0.0.1", port: ports[i], secret: secret)
            edit(&s)
            return s
        }
        let key = Data(repeating: 7, count: 16).base64EncodedString()
        let config: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [
                inbound(0, "vless", ["clients": [["id": uuid]], "decryption": "none"]),
                inbound(1, "vmess", ["clients": [["id": uuid]]], ["network": "ws", "wsSettings": ["path": "/ws"]]),
                inbound(2, "shadowsocks", ["method": "2022-blake3-aes-128-gcm", "password": key]),
                inbound(3, "trojan", ["clients": [["password": "pw"]]], ["network": "raw", "security": "tls", "tlsSettings": tls]),
                inbound(4, "vless", ["clients": [["id": uuid, "flow": "xtls-rprx-vision"]], "decryption": "none"],
                        ["network": "raw", "security": "reality", "realitySettings": [
                            "target": "127.0.0.1:\(ports[3])", "serverNames": ["test.example"], "privateKey": keys[0], "shortIds": ["ab12"]] as [String: Any]]),
                inbound(5, "hysteria", ["version": 2, "users": [["auth": "hpw"]]],
                        ["network": "hysteria", "security": "tls", "tlsSettings": tls.merging(["alpn": ["h3"]]) { a, _ in a },
                         "hysteriaSettings": ["version": 2, "auth": "hpw"] as [String: Any],
                         "finalmask": ["udp": [["type": "salamander", "settings": ["password": "obobob"]] as [String: Any]]]]),
                inbound(6, "vless", ["clients": [["id": uuid]], "decryption": "none"],
                        ["network": "grpc", "grpcSettings": ["serviceName": "svc"]]),
                inbound(7, "vless", ["clients": [["id": uuid]], "decryption": "none"],
                        ["network": "xhttp", "xhttpSettings": ["path": "/x"]]),
            ],
            "outbounds": [["protocol": "freedom", "settings": ["redirect": "127.0.0.1:\(web.port)", "finalRules": [["action": "allow"]]] as [String: Any]]],
        ]
        servers = [
            server(0, .vless, "VLESS", uuid),
            server(1, .vmess, "VMess ws", uuid) { $0.network = "ws"; $0.path = "/ws" },
            server(2, .shadowsocks, "Shadowsocks", key) { $0.method = "2022-blake3-aes-128-gcm" },
            server(3, .trojan, "Trojan TLS", "pw") { $0.security = "tls"; $0.sni = "test.example"; $0.pinnedCert = pin },
            server(4, .vless, "Reality", uuid) {
                $0.security = "reality"; $0.sni = "test.example"; $0.publicKey = keys[1]; $0.shortID = "ab12"; $0.flow = "xtls-rprx-vision"
            },
            server(5, .hysteria2, "Hysteria2", "hpw") { $0.security = "tls"; $0.sni = "test.example"; $0.pinnedCert = pin; $0.obfsPassword = "obobob" },
            server(6, .vless, "gRPC", uuid) { $0.network = "grpc"; $0.serviceName = "svc" },
            server(7, .vless, "XHTTP", uuid) { $0.network = "xhttp"; $0.path = "/x" },
        ]
        core = try Core(paths: paths, config: config)
        try await core.waitUntilReady(port: ports[7])
    }
    deinit { core.stop() }
}

let page = URL(string: "http://test.example/")!

@Suite(.enabled(if: LocalServer.bin != nil, "needs an Xray core"))
@MainActor struct EndToEndTests {
    func until(_ seconds: Double = 12, _ done: () -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(30)) }
        return done()
    }

    func model(_ mac: FakeMac, _ paths: Paths, _ servers: [Server]) throws -> AppModel {
        var d = AppData()
        d.servers = servers
        d.selected = servers.first?.id
        d.routing.region = "RU"
        try paths.save(d, to: paths.data)
        let proxy = SystemProxy(file: paths.proxyBackup, run: { try mac.run($0) }, isListening: { _ in true })
        return AppModel(paths: paths, proxy: proxy, page: page, changesSystemProxy: true, listSources: [])
    }

    @Test func everyProtocolCarriesTraffic() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths)
        var broken = local.servers[0]
        broken.name = "Broken"
        broken.secret = "99999999-2222-3333-4444-555555555555"
        var invalid = local.servers[2]
        invalid.name = "Invalid"
        invalid.secret = "not a valid key"
        let r = await ServerTester.run(local.servers + [broken, invalid], paths: paths, page: page)
        for s in local.servers { #expect((r[s.id] ?? nil) != nil, "\(s.name) carried nothing") }
        #expect(r.keys.contains(broken.id) && r[broken.id]! == nil)
        #expect(r.keys.contains(invalid.id) && r[invalid.id]! == nil)
    }

    @Test func connectCountSwitchDisconnect() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths), mac = FakeMac()
        mac.set("Wi-Fi", "127.0.0.1", "7890")
        let m = try model(mac, paths, local.servers)
        m.connect()
        #expect(m.phase == .checking && mac.web("Wi-Fi") == "true 127.0.0.1:7890")
        #expect(await until { m.phase == .on })
        #expect(m.level == .good, "\(m.quality.checks)")
        let port = Int(mac.web("Wi-Fi").split(separator: ":").last!)!
        #expect(port != 7890 && Ports.isListening(port))

        // Home network addresses skip the server.
        let home = URLSessionConfiguration.ephemeral
        home.connectionProxyDictionary = Probe.proxy(port)
        let near = try await TinyWeb()
        let (small, _) = try await URLSession(configuration: home).data(from: URL(string: "http://127.0.0.1:\(near.port)/bytes/300000")!)
        #expect(small.count == 300_000)

        // Two million bytes through the proxy must show up in the ledger.
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = Probe.proxy(port)
        let (body, _) = try await URLSession(configuration: c).data(from: URL(string: "http://test.example/bytes/2000000")!)
        #expect(body.count == 2_000_000)
        let first = local.servers[0].id, second = local.servers[4].id
        #expect(await until(6) { m.ledger.usage(first, .today).total > 2_000_000 })
        #expect(m.ledger.usage(first, .today).total < 2_200_000)

        let nearby = m.ledger.services(.today).first { $0.id == "home" }
        #expect(nearby.map { $0.direct.total > 300_000 && $0.server.total == 0 } == true)

        // Changing server keeps macOS on the same port the whole time.
        m.connect(to: local.servers[4])
        #expect(await until { m.phase == .on && m.selected?.id == second })
        #expect(mac.web("Wi-Fi") == "true 127.0.0.1:\(port)")
        #expect(m.ledger.usage(second, .today).total < 200_000, "the first server's traffic must not move to the second")

        // The core dying brings it back without a click.
        let pid = Int32(try String(contentsOf: paths.pid, encoding: .utf8))!
        kill(pid, SIGKILL)
        #expect(await until { m.phase == .on && (try? String(contentsOf: paths.pid, encoding: .utf8)) != String(pid) && Ports.isListening(port) })

        m.disconnect()
        #expect(await until { mac.web("Wi-Fi") == "true 127.0.0.1:7890" && !Ports.isListening(port) })
        #expect(mac.web("USB LAN").hasPrefix("false") && m.phase == .off)
        // The totals are saved just after the port closes.
        #expect(await until { (paths.load(Ledger.self, from: paths.ledger)?.usage(first, .today).total ?? 0) > 2_000_000 })
    }

    @Test func deadServerNeverTouchesTheMac() async throws {
        let paths = try LocalServer.paths(), mac = FakeMac()
        let dead = Server(kind: .trojan, name: "Dead", address: "127.0.0.1", port: Ports.free(1)[0], secret: "x")
        let m = try model(mac, paths, [dead])
        m.connect()
        #expect(await until(40) { m.phase == .off && m.problem != nil })
        #expect(mac.web("Wi-Fi").hasPrefix("false") && !m.problem!.isEmpty)
    }

    @Test func switchingToADeadServerStaysClosed() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths), mac = FakeMac()
        let dead = Server(kind: .trojan, name: "Dead", address: "127.0.0.1", port: Ports.free(1)[0], secret: "x")
        let m = try model(mac, paths, [local.servers[0], dead])
        m.connect()
        #expect(await until { m.phase == .on })
        m.connect(to: dead)
        #expect(await until(40) { m.phase == .on && m.level == .lost })
        #expect(mac.web("Wi-Fi").hasPrefix("true 127.0.0.1:"), "must not fall back to the open connection by itself")
        m.shutdown()
        #expect(mac.web("Wi-Fi").hasPrefix("false"))
    }

    @Test func impatientClickingEndsClean() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths), mac = FakeMac()
        let m = try model(mac, paths, local.servers)
        for wait in [0, 5, 30, 80, 150, 220, 300, 400] {
            m.connect(to: local.servers[wait % 3])
            try await Task.sleep(for: .milliseconds(wait))
            if wait % 20 == 0 { m.connect(to: local.servers[1]) }
            m.disconnect()
        }
        try await Task.sleep(for: .seconds(3))
        #expect(m.phase == .off && mac.web("Wi-Fi").hasPrefix("false") && mac.web("USB LAN").hasPrefix("false"))
        #expect(!FileManager.default.fileExists(atPath: paths.pid.path))
        m.connect()
        #expect(await until { m.phase == .on }, "\(m.phase) \(m.problem ?? "") \(m.events.suffix(4).map(\.text)) \(m.coreLog.suffix(4))")
        m.shutdown()
        #expect(mac.web("Wi-Fi").hasPrefix("false"))
    }

    @Test func survivesAPortTakenAtTheLastMoment() async throws {
        let setup = try LocalServer.paths(), local = try await LocalServer(setup)
        for _ in 0..<3 {
            let models = try (0..<4).map { _ in try model(FakeMac(), LocalServer.paths(), local.servers) }
            models.forEach { $0.connect() }
            for m in models { #expect(await until { m.phase == .on }, "\(m.phase) \(m.problem ?? "")") }
            models.forEach { $0.shutdown() }
        }
    }

    @Test func recoversAfterACrash() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths), mac = FakeMac()
        mac.set("Wi-Fi", "proxy.corp", "8080")
        let first = try model(mac, paths, local.servers)
        first.connect()
        #expect(await until { first.phase == .on })
        // A new launch while the old settings are still in place, as after a crash.
        let second = try model(mac, paths, local.servers)
        second.start()
        #expect(mac.web("Wi-Fi") == "true proxy.corp:8080")
        second.shutdown()
        first.shutdown()
    }

    @Test func routingRulesAreAccepted() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths)
        for region in ["RU", "CN", "IR", "DE", ""] {
            for rest in [true, false] {
                var r = Routing()
                r.region = region
                r.restViaServer = rest
                r.regionDirect = rest
                r.rules = [SiteRule(domain: "github.com", viaServer: true), SiteRule(domain: "apple.com", viaServer: false)]
                let ports = Ports.free(2)
                let core = try Core(paths: paths, config: XrayConfig.main(server: local.servers[0], routing: r, rules: paths.ruleData(region: region), port: ports[0], metricsPort: ports[1]))
                do { try await core.waitUntilReady(port: ports[0]) } catch { Issue.record("\(region) \(rest): \(error.localizedDescription)") }
                core.stop()
            }
        }
        #expect(!paths.ruleData(region: "RU").ips.isEmpty && !paths.ruleData(region: "RU").sites.isEmpty)
    }

    /// Checks this Mac's own v2rayN list without connecting anywhere. Prints counts only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PASSAGE_TEST_REAL"] != nil)) func realImport() async throws {
        let paths = try LocalServer.paths(), r = try V2rayNImport.read()
        var ok = 0
        for s in r.servers {
            let ports = Ports.free(2)
            let core = try Core(paths: paths, config: XrayConfig.main(server: s, routing: Routing(), rules: .init(), port: ports[0], metricsPort: ports[1]))
            do { try await core.waitUntilReady(port: ports[0]); ok += 1 } catch { print("REAL config refused for a \(s.kind.title) server") }
            core.stop()
        }
        print("REAL servers \(r.servers.count), accepted \(ok), skipped \(r.skipped), subscriptions \(r.subscriptions.count), totals \(r.totals.count)")
        #expect(ok == r.servers.count)
    }
}
