import Foundation
import SQLite3

/// Reads v2rayN's own database. Opens it read-only and never writes to it.
public enum V2rayNImport {
    public struct Result: Sendable {
        public var servers: [Server] = []
        public var subscriptions: [Subscription] = []
        /// All-time bytes v2rayN counted, by server id.
        public var totals: [String: Usage] = [:]
        public var skipped = 0
    }

    public static var defaultDatabase: URL {
        URL.homeDirectory.appending(path: "Library/Application Support/v2rayN/guiConfigs/guiNDB.db")
    }

    public static var isAvailable: Bool { FileManager.default.fileExists(atPath: defaultDatabase.path) }

    public static func read(_ file: URL = defaultDatabase) throws -> Result {
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw PassageError("Couldn't open v2rayN's server list.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        var result = Result()
        var subs = Set<String>()
        for row in try rows(db, "SELECT * FROM SubItem") {
            guard let id = row["Id"], let url = row["Url"], !url.isEmpty else { continue }
            var sub = Subscription(id: id, name: row["Remarks"] ?? "Subscription", url: url)
            sub.userAgent = row["UserAgent"] ?? ""
            result.subscriptions.append(sub)
            subs.insert(id)
        }
        var ids: [String: String] = [:]
        for row in try rows(db, "SELECT * FROM ProfileItem") {
            guard var server = server(row) else { result.skipped += 1; continue }
            if let sub = row["Subid"], subs.contains(sub) { server.subscriptionID = sub }
            if let index = row["IndexId"] { ids[index] = server.id }
            result.servers.append(server)
        }
        // Older versions may not have the statistics table.
        for row in (try? rows(db, "SELECT * FROM ServerStatItem")) ?? [] {
            guard let index = row["IndexId"], let id = ids[index] else { continue }
            let use = Usage(up: Int64(row["TotalUp"] ?? "") ?? 0, down: Int64(row["TotalDown"] ?? "") ?? 0)
            if use.total > 0 { result.totals[id, default: Usage()] += use }
        }
        return result
    }

    static func rows(_ db: OpaquePointer?, _ sql: String) throws -> [[String: String]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw PassageError("v2rayN's server list has a format Passage doesn't know.")
        }
        defer { sqlite3_finalize(stmt) }
        var out: [[String: String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String: String] = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                if let text = sqlite3_column_text(stmt, i) { row[String(cString: sqlite3_column_name(stmt, i))] = String(cString: text) }
            }
            out.append(row)
        }
        return out
    }

    static func server(_ r: [String: String]) -> Server? {
        let kinds: [String: ServerKind] = ["1": .vmess, "3": .shadowsocks, "5": .vless, "6": .trojan, "7": .hysteria2]
        guard let kind = kinds[r["ConfigType"] ?? ""], let address = r["Address"], !address.isEmpty,
              let port = Int(r["Port"] ?? ""), (1...65535).contains(port) else { return nil }
        func json(_ k: String) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data((r[k] ?? "").utf8)) as? [String: Any]) ?? [:]
        }
        let proto = json("ProtoExtra"), transport = json("TransportExtra")
        // Newer versions moved fields into JSON columns; older ones use the plain columns.
        func pick(_ new: Any?, _ old: String) -> String {
            if let s = new as? String, !s.isEmpty { return s }
            return r[old] ?? ""
        }
        let secret = pick(r["Password"], "Id")
        guard !secret.isEmpty else { return nil }
        let name = r["Remarks"] ?? ""
        var s = Server(kind: kind, name: name.isEmpty ? address : name, address: address, port: port, secret: secret)
        s.flow = pick(proto["Flow"], "Flow")
        switch kind {
        case .vmess: s.method = pick(proto["VmessSecurity"], "Security")
        case .shadowsocks: s.method = pick(proto["SsMethod"], "Security")
        case .vless: s.encryption = pick(proto["VlessEncryption"], "Security")
        case .hysteria2:
            s.obfsPassword = pick(proto["SalamanderPass"], "Path")
            s.hopPorts = pick(proto["Ports"], "Ports")
        case .trojan: break
        }
        s.security = r["StreamSecurity"] ?? ""
        if s.security == "none" { s.security = "" }
        if kind == .hysteria2 { s.security = "tls" }
        s.sni = r["Sni"] ?? ""
        s.alpn = r["Alpn"] ?? ""
        s.fingerprint = r["Fingerprint"] ?? ""
        s.publicKey = r["PublicKey"] ?? ""
        s.shortID = r["ShortId"] ?? ""
        s.spiderX = r["SpiderX"] ?? ""
        s.mldsa65Verify = r["Mldsa65Verify"] ?? ""
        s.ech = r["EchConfigList"] ?? ""
        s.pinnedCert = r["CertSha"] ?? ""
        s.allowInsecure = (r["AllowInsecure"] ?? "").lowercased() == "true"
        guard kind != .hysteria2 else { return s }
        s.network = LinkParser.normalNetwork(r["Network"])
        s.headerType = pick(transport["RawHeaderType"], "HeaderType")
        s.host = pick(transport["Host"], "RequestHost")
        s.path = pick(transport["Path"], "Path")
        if s.network == "grpc" {
            s.serviceName = pick(transport["GrpcServiceName"], "Path")
            s.authority = pick(transport["GrpcAuthority"], "RequestHost")
            s.mode = pick(transport["GrpcMode"], "HeaderType")
        } else if s.network == "xhttp" {
            s.mode = pick(transport["XhttpMode"], "HeaderType")
            s.extra = pick(transport["XhttpExtra"], "Extra")
        }
        return XrayConfig.networks.contains(s.network) ? s : nil
    }
}
