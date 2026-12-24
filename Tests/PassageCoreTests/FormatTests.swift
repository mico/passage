import Foundation
import SQLite3
import Testing
@testable import PassageCore

let uuid = "11111111-2222-3333-4444-555555555555"

@Suite struct LinkTests {
    @Test func vlessReality() throws {
        let s = try #require(LinkParser.parse("vless://\(uuid)@example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.apple.com&fp=chrome&pbk=KEY_-1&sid=ab12&spx=%2F&type=tcp#Frank%20furt"))
        #expect(s.kind == .vless && s.name == "Frank furt" && s.port == 443 && s.secret == uuid)
        #expect(s.network == "raw" && s.security == "reality" && s.publicKey == "KEY_-1" && s.shortID == "ab12" && s.spiderX == "/")
        #expect(s.flow == "xtls-rprx-vision")
    }

    @Test func vlessWebSocketAndIPv6() throws {
        let s = try #require(LinkParser.parse("vless://\(uuid)@[2001:db8::1]:8443?security=tls&type=ws&host=cdn.example.com&path=%2Fws%3Fed%3D2048#x"))
        #expect(s.address == "2001:db8::1" && s.port == 8443 && s.path == "/ws?ed=2048" && s.host == "cdn.example.com")
    }

    @Test func vmess() throws {
        let json = #"{"v":"2","ps":"Test","add":"example.com","port":"443","id":"\#(uuid)","aid":0,"net":"ws","type":"none","host":"h.example","path":"/p","tls":"tls","sni":"s.example"}"#
        let s = try #require(LinkParser.parse("vmess://" + Data(json.utf8).base64EncodedString()))
        #expect(s.kind == .vmess && s.network == "ws" && s.security == "tls" && s.sni == "s.example" && s.name == "Test")
    }

    @Test func shadowsocksForms() throws {
        let user = Data("aes-256-gcm:pa:ss".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let modern = try #require(LinkParser.parse("ss://\(user)@1.2.3.4:8388#A"))
        #expect(modern.method == "aes-256-gcm" && modern.secret == "pa:ss" && modern.name == "A")
        let old = try #require(LinkParser.parse("ss://" + Data("aes-256-gcm:pw@1.2.3.4:8388".utf8).base64EncodedString() + "#B"))
        #expect(old.secret == "pw" && old.port == 8388 && old.name == "B")
        let plain = try #require(LinkParser.parse("ss://2022-blake3-aes-128-gcm:a%2Fb%3D@1.2.3.4:1#C"))
        #expect(plain.secret == "a/b=")
        #expect(LinkParser.parse("ss://\(user)@1.2.3.4:8388?plugin=obfs-local#A") == nil)
    }

    @Test func trojanAndHysteria() throws {
        let t = try #require(LinkParser.parse("trojan://p%40ss@example.com:443?sni=a.b#T"))
        #expect(t.secret == "p@ss" && t.security == "tls")
        let h = try #require(LinkParser.parse("hy2://pw@example.com:443,20000-30000/?obfs=salamander&obfs-password=zz&insecure=1&sni=q.w#H"))
        #expect(h.port == 443 && h.hopPorts == "443,20000-30000" && h.obfsPassword == "zz" && h.allowInsecure)
        #expect(LinkParser.parse("hysteria2://pw@example.com#H")?.port == 443)
    }

    @Test func rejectsRubbish() {
        for s in ["", "hello", "vless://", "vless://@host:443", "vless://id@host:0", "vless://id@host:99999", "vmess://%%%", "tuic://a@b:1", "ss://"] {
            #expect(LinkParser.parse(s) == nil, "\(s)")
        }
    }

    @Test func subscriptionBody() {
        let body = "trojan://a@b.c:1#one\r\ntrojan://a@b.c:2#two\ntuic://x@y:3#no\n"
        for text in [body, Data(body.utf8).base64EncodedString()] {
            let r = LinkParser.parseList(text)
            #expect(r.servers.map(\.name) == ["one", "two"] && r.skipped == 1)
        }
    }

    @Test func providerInfo() {
        let i = SubscriptionClient.parseInfo("upload=1000; download=2000; total=10000; expire=1767225600")
        #expect(i.used == 3000 && i.total == 10000 && i.expires == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(SubscriptionClient.parseInfo("total=0; expire=0") == .init())
    }

    @Test func identitySurvivesRename() throws {
        var a = try #require(LinkParser.parse("trojan://p@Example.com:443#A"))
        let id = a.id
        a.name = "B"
        a.subscriptionID = "x"
        #expect(a.id == id)
        a.port = 444
        #expect(a.id != id)
    }

    @Test func domains() {
        #expect(SiteRule.cleanDomain(" https://www.GitHub.com/a?b ") == "github.com")
        #expect(SiteRule.cleanDomain("*.example.co.uk") == "example.co.uk")
        #expect(SiteRule.cleanDomain("example.com:8080") == "example.com")
        for bad in ["", "nodots", "a b.com", ".com", "geosite:cn"] { #expect(SiteRule.cleanDomain(bad) == nil, "\(bad)") }
    }
}

@Suite struct TrafficTests {
    let day = Date(timeIntervalSince1970: 1_766_480_000)

    @Test func periods() {
        var l = Ledger()
        l.add(Usage(up: 1, down: 2), server: "a", on: day)
        l.add(Usage(up: 10, down: 0), server: "a", on: day.addingTimeInterval(-3 * 86400))
        l.add(Usage(up: 100, down: 0), server: "a", on: day.addingTimeInterval(-60 * 86400))
        l.setImported(["a": Usage(up: 1000, down: 0)])
        l.setImported(["a": Usage(up: 1000, down: 0)])
        #expect(l.usage("a", .today, now: day).total == 3)
        #expect(l.usage("a", .month, now: day).total == 13)
        #expect(l.usage("a", .all, now: day).total == 1113)
        #expect(l.usage("b", .all, now: day).total == 0)
    }

    @Test func servicesByLine() throws {
        let now = Date(timeIntervalSince1970: 1_798_000_000), old = now.addingTimeInterval(-60 * 86400)
        // Files from before services were counted must keep their totals.
        let saved = #"{"days":{"a":{"2026-12-23":{"up":1,"down":2}}},"imported":{},"sinceReport":{"s":7}}"#
        var l = try JSONDecoder().decode(Ledger.self, from: Data(saved.utf8))
        #expect(l.usage("a", .all).total == 3 && l.sinceReport["s"] == 7 && l.services(.all).isEmpty)

        l.add(Usage(up: 0, down: 500), tag: "direct:spotify", on: old)
        l.add(Usage(up: 0, down: 50), tag: "direct:spotify", on: old.addingTimeInterval(86400))
        l.add(Usage(up: 0, down: 100), tag: "direct:spotify", on: now)
        l.add(Usage(up: 5, down: 5), tag: "proxy:spotify", on: now)
        l.add(Usage(up: 0, down: 900), tag: "proxy", on: now)
        l.add(Usage(up: 0, down: 300), tag: "proxy:youtube", on: now)
        l = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(l))
        let today = l.services(.today, now: now)
        #expect(today.map(\.name) == ["YouTube", "Spotify", "Everything else"])
        #expect(today[1].server.total == 10 && today[1].direct.total == 100)
        #expect(l.services(.all, now: now).first { $0.id == "spotify" }?.direct.total == 650)
        #expect(l.servicesSince == old)
    }

    @Test func sinceProviderReport() {
        var l = Ledger()
        l.add(Usage(up: 5, down: 5), server: "a", subscription: "s")
        #expect(l.sinceReport["s"] == 10)
        l.providerReported("s")
        #expect(l.sinceReport["s"] == 0)
    }

    @Test func countersSurviveRestart() {
        var d = CounterDelta()
        #expect(d.update(Usage(up: 10, down: 100)).total == 110)
        #expect(d.update(Usage(up: 15, down: 150)).total == 55)
        #expect(d.update(Usage(up: 2, down: 3)).total == 5)
    }

    @Test func allowance() {
        #expect(Allowance(limit: 100, used: 96, fromProvider: true).isLow)
        #expect(!Allowance(limit: 100, used: 64, fromProvider: true).isLow)
        #expect(Allowance(limit: 100, used: 140, fromProvider: true).left == 0)
    }

    @Test func bytes() {
        #expect(formatBytes(0) == "0 B" && formatBytes(41_600_000_000) == "41.6 GB")
        #expect(formatBytes(999_999) == "1 MB" && formatBytes(212_400_000_000) == "212 GB" && formatBytes(1500) == "2 KB")
    }
}

@Suite struct QualityTests {
    func level(_ ms: [Int?]) -> Level {
        var q = Quality()
        for m in ms { q.add(Check(ms: m)) }
        return q.level
    }

    @Test func levels() {
        #expect(level([]) == .off)
        #expect(level([42, 50, 45]) == .good)
        #expect(level([42, 900, 45, 44, 43, 42]) == .good, "one slow page is not a problem")
        #expect(level([42, nil, 45, 44, 43, 42]) == .fair)
        #expect(level([300, 310, 290]) == .fair)
        #expect(level([700, 600, 800]) == .poor)
        #expect(level([42, nil, 45, nil, 43, 42]) == .poor)
        #expect(level([42, 42, 42, nil, nil]) == .lost)
        #expect(level([nil]) == .lost)
        #expect(level([nil, nil, 40]) == .poor)
    }

    @Test func scores() {
        #expect(Check.score(nil) == 0 && Check.score(40) == 10 && Check.score(200) == 8 && Check.score(9999) == 1)
        #expect(Check.score(450) == 5 && Check.score(451) == 4)
    }

    @Test func hourAndPruning() {
        var q = Quality()
        let now = Date.now
        q.add(Check(date: now.addingTimeInterval(-7200), ms: 1))
        q.add(Check(date: now.addingTimeInterval(-90), ms: 50))
        q.add(Check(date: now, ms: nil))
        #expect(q.checks.count == 2)
        let m = q.minutes(now: now)
        #expect(m.count == 60 && m[59] == 0 && m[58] == 10 && m[0] == nil)
    }
}

@Suite struct ImportTests {
    @Test func readsBothLayouts() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE SubItem(Id, Remarks, Url, UserAgent);
        INSERT INTO SubItem VALUES('s1','Work','https://example.com/sub','');
        CREATE TABLE ProfileItem(IndexId, ConfigType, Address, Port, Id, Security, Network, Remarks, HeaderType, RequestHost, Path, StreamSecurity, Subid, Flow, Sni, PublicKey, ShortId, Password, ProtoExtra, TransportExtra);
        INSERT INTO ProfileItem VALUES('1',5,'new.example',443,'','','raw','New','','','','reality','s1','','a.b','PK','01','\(uuid)','{"Flow":"xtls-rprx-vision","VlessEncryption":"none"}','{"RawHeaderType":"none"}');
        INSERT INTO ProfileItem VALUES('2',1,'old.example',80,'\(uuid)','auto','ws','Old','','h.example','/ws','','','','','','','','','');
        INSERT INTO ProfileItem VALUES('3',7,'hy.example',443,'','','','Hy','','','','tls','','','x.y','','','pw','{"SalamanderPass":"ob"}','');
        INSERT INTO ProfileItem VALUES('4',8,'tuic.example',443,'x','','','T','','','','','','','','','','x','','');
        CREATE TABLE ServerStatItem(IndexId, TotalUp, TotalDown, TodayUp, TodayDown, DateNow);
        INSERT INTO ServerStatItem VALUES('1',10,20,0,0,0);
        INSERT INTO ServerStatItem VALUES('9',10,20,0,0,0);
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let r = try V2rayNImport.read(file)
        #expect(r.servers.map(\.name) == ["New", "Old", "Hy"] && r.skipped == 1 && r.subscriptions.count == 1)
        #expect(r.servers[0].flow == "xtls-rprx-vision" && r.servers[0].secret == uuid && r.servers[0].subscriptionID == "s1")
        #expect(r.servers[1].secret == uuid && r.servers[1].path == "/ws" && r.servers[1].host == "h.example")
        #expect(r.servers[2].obfsPassword == "ob")
        #expect(r.totals == [r.servers[0].id: Usage(up: 10, down: 20)])
    }
}
