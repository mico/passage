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
        #expect(a?.host == "example.com" && b?.host == "example.com")
        func host(_ target: String) -> String? { AppMeter.connection("x from 127.0.0.1:5 accepted \(target) [local >> proxy]")?.host }
        #expect(host("http://example.com/a:1?b=//c") == "example.com" && host("http://example.com:8080/") == "example.com")
        #expect(host("tcp:1.2.3.4:443") == "1.2.3.4" && host("tcp:[2606:4700::1]:443") == "2606:4700::1")
        #expect(host("//[2606:4700::1]:443") == "2606:4700::1")
        #expect(AppMeter.isConnection("2026/12/24 11:58:02.87 from DNS accepted https://1.1.1.1/dns-query [dns -> proxy]"))
        #expect(!AppMeter.isConnection("2026/12/24 11:58:02.87 [Error] app: request from here accepted then failed"))
        #expect(AppMeter.connection("2026/12/24 11:58:00 [Warning] core: Xray 26.11.9 started") == nil)
    }

    @Test func namesSites() {
        #expect(SiteUse.name(host: "a.b.Example.com") == "example.com" && SiteUse.name(host: "example.com") == "example.com")
        #expect(SiteUse.name(host: "www.example.co.uk") == "example.co.uk" && SiteUse.name(host: "a.example.io") == "example.io")
        #expect(SiteUse.name(host: "1.2.3.4") == "1.2.3.4" && SiteUse.name(host: "2606:4700::1") == "2606:4700::1")
    }

    @Test func tellsAssistantsApart() {
        #expect(Service.counting("api.anthropic.com") == "claude" && Service.counting("chatgpt.com") == "chatgpt")
        #expect(Service.counting("cursor.com") == "ai-other")
        #expect(Service.title("ai") != "ai", "totals from earlier versions still need a name")
    }

    @Test func namesApps() {
        #expect(AppMeter.name(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") == "Finder")
        #expect(AppMeter.name(path: "/Applications/No Such.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper") == "No Such")
        #expect(AppMeter.name(path: "/opt/homebrew/bin/uv") == "uv")
        #expect(AppMeter.name("gone.99999999") == "gone")
    }

    @Test func nettopReportsAtOnceAndRests() async throws {
        func run(_ tool: String, _ args: [String]) throws -> String {
            let p = Process(), out = Pipe()
            p.executableURL = URL(filePath: tool)
            p.arguments = args
            p.standardOutput = out
            try p.run()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Lists only this process, which has little open, like a Mac where little happens.
        let web = try await TinyWeb(), session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        _ = try await session.data(from: URL(string: "http://127.0.0.1:\(web.port)/")!)
        let meter = AppMeter()
        meter.start(port: 1, corePID: 0, only: getpid())
        defer { meter.stop() }
        let script = try #require(meter.nettop)
        // The first start on a fresh Mac can be slow. Held back in a pipe, this little would take minutes.
        let end = Date.now.addingTimeInterval(20)
        while meter.listings < 3, Date.now < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(script.isRunning && meter.listings >= 3, "\(meter.listings) listings")
        let nettop = try run("/usr/bin/pgrep", ["-P", "\(script.processIdentifier)"])
        #expect(Int32(nettop) != nil)
        // Like "0:00.06". Spinning takes at least a second of processor time for each second.
        let time = try run("/bin/ps", ["-o", "time=", "-p", nettop])
        let parts = time.split(separator: ":").compactMap { Double($0) }
        #expect(parts.count == 2 && parts[0] == 0 && parts[1] < 1, "nettop used \(time)")
        meter.stop()
        try await Task.sleep(for: .seconds(1))
        #expect(try run("/bin/ps", ["-o", "pid=", "-p", nettop]).isEmpty, "nettop is still running")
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
        let far = m.sites[""]?.first { $0.name == "test.example" }, home = m.sites[Service.home]?.first { $0.name == "127.0.0.1" }
        // Passage's own connection check loads a page from the same site, so curl only has to come first.
        #expect((far?.server ?? 0) >= 9_000_000 && far?.direct == 0 && far?.apps.first == "curl", "\(m.sites)")
        #expect((home?.direct ?? 0) >= 6_000_000 && home?.server == 0)
        #expect(!m.coreLog.contains { $0.contains(" accepted ") }, "the list of connections must not reach the log")
        m.shutdown()
    }
}
