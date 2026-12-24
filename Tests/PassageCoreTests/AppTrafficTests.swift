import Foundation
import Testing
@testable import PassageCore

struct AppTrafficTests {
    private func read(_ reader: inout FlowReader, _ listing: String) -> [FlowReader.Use] {
        (listing + "\n,bytes_in,bytes_out,").split(separator: "\n").flatMap { reader.read(String($0)) }
    }

    @Test func countsWhatGoesToPassage() {
        var r = FlowReader(port: 17890)
        #expect(r.read(",bytes_in,bytes_out,").isEmpty)
        // Whatever was there before counting began is left out.
        #expect(read(&r, "Old App.1,900,100,\ntcp4 127.0.0.1:50001<->127.0.0.1:17890,900,100,").isEmpty)
        #expect(read(&r, "Old App.1,950,100,\ntcp4 127.0.0.1:50001<->127.0.0.1:17890,950,100,")
            == [.init(process: "Old App.1", port: 50001, bytes: 50)])
        // A new download, then its unseen last part after it closed, then nothing new.
        #expect(read(&r, "curl.2,1000,10,\ntcp4 127.0.0.1:50002<->127.0.0.1:17890,1000,10,") == [.init(process: "curl.2", port: 50002, bytes: 1010)])
        #expect(read(&r, "curl.2,5000,10,") == [.init(process: "curl.2", port: 50002, bytes: 4000)])
        #expect(read(&r, "curl.2,5000,10,").isEmpty)
        // Never seen connected to Passage, or connected to something else.
        #expect(read(&r, "psql.3,7000,10,").isEmpty)
        #expect(read(&r, "node.4,300,0,\ntcp4 127.0.0.1:50003<->127.0.0.1:17890,100,0,\ntcp4 127.0.0.1:50004<->127.0.0.1:5432,200,0,")
            == [.init(process: "node.4", port: 50003, bytes: 100)])
        #expect(read(&r, "node.4,9000,0,").isEmpty, "leftovers could belong to the database")
        // The same number given to a new process.
        #expect(read(&r, "curl.2,60,0,\ntcp4 127.0.0.1:50005<->127.0.0.1:17890,60,0,") == [.init(process: "curl.2", port: 50005, bytes: 60)])
        #expect(read(&r, "x.5,1,1,\ntcp4 127.0.0.1:17890<->*:*,,,\nnonsense").isEmpty)
    }

    @Test func readsConnections() {
        let a = AppMeter.connection("2026/12/24 11:58:02.836198 from 127.0.0.1:57490 accepted //example.com:443 [local >> direct:home]")
        #expect(a?.port == 57490 && a?.tag == "direct:home")
        let b = AppMeter.connection("2026/12/24 11:58:02.870040 from tcp:127.0.0.1:57496 accepted tcp:example.com:80 [local -> proxy]")
        #expect(b?.port == 57496 && b?.tag == "proxy")
        #expect(AppMeter.isConnection("2026/12/24 11:58:02.87 from DNS accepted https://1.1.1.1/dns-query [dns -> proxy]"))
        #expect(!AppMeter.isConnection("2026/12/24 11:58:02.87 [Error] app: request from here accepted then failed"))
        #expect(AppMeter.connection("2026/12/24 11:58:00 [Warning] core: Xray 26.11.9 started") == nil)
    }

    @Test func namesApps() {
        #expect(AppMeter.name(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") == "Finder")
        #expect(AppMeter.name(path: "/Applications/No Such.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper") == "No Such")
        #expect(AppMeter.name(path: "/opt/homebrew/bin/uv") == "uv")
        #expect(AppMeter.name("gone.99999999") == "gone")
    }
}

extension EndToEndTests {
    @Test func countsPerApp() async throws {
        let paths = try LocalServer.paths(), local = try await LocalServer(paths), mac = FakeMac(), near = try await TinyWeb()
        let m = try model(mac, paths, local.servers)
        m.connect()
        #expect(await until { m.phase == .on })
        let port = Int(mac.web("Wi-Fi").split(separator: ":").last!)!
        // Lets the first listing pass, which only sets the starting point.
        try await Task.sleep(for: .seconds(3))
        for url in ["http://test.example/bytes/9000000", "http://127.0.0.1:\(near.port)/bytes/6000000"] {
            let p = Process()
            p.executableURL = URL(filePath: "/usr/bin/curl")
            p.arguments = ["-q", "-s", "-p", "--limit-rate", "3M", "--noproxy", "", "-x", "http://127.0.0.1:\(port)", "-o", "/dev/null", url]
            try p.run()
        }
        func curl() -> AppUse? { m.apps.first { $0.name == "curl" } }
        #expect(await until(15) { (curl()?.server ?? 0) >= 9_000_000 && (curl()?.direct ?? 0) >= 6_000_000 }, "\(m.apps)")
        // Other tests may run curl too, but never through this port.
        #expect((curl()?.server ?? 0) < 9_100_000 && (curl()?.direct ?? 0) < 6_100_000)
        #expect(!m.coreLog.contains { $0.contains(" accepted ") }, "the list of connections must not reach the log")
        m.shutdown()
    }
}
