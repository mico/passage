import Foundation

public enum LinkParser {
    public struct Result: Sendable {
        public var servers: [Server] = []
        public var skipped = 0
    }

    /// Reads pasted text or a subscription body: plain links, or the same list in base64.
    public static func parseList(_ text: String) -> Result {
        var body = text
        if !text.contains("://"), let decoded = decodeBase64(text) { body = decoded }
        var result = Result()
        for line in body.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.contains("://") else { continue }
            if let server = parse(s) { result.servers.append(server) } else { result.skipped += 1 }
        }
        return result
    }

    public static func parse(_ link: String) -> Server? {
        guard let r = link.range(of: "://") else { return nil }
        let server: Server?
        switch link[..<r.lowerBound].lowercased() {
        case "vless": server = parseURL(link, .vless)
        case "trojan": server = parseURL(link, .trojan)
        case "hysteria2", "hy2": server = parseURL(link, .hysteria2)
        case "vmess": server = parseVMess(link, String(link[r.upperBound...]))
        case "ss": server = parseShadowsocks(String(link[r.upperBound...]))
        default: server = nil
        }
        guard let server, !server.address.isEmpty, (1...65535).contains(server.port), !server.secret.isEmpty,
              XrayConfig.networks.contains(server.network) else { return nil }
        return server
    }

    // MARK: - Pieces

    struct Parts {
        var user = "", host = "", port = "", query: [String: String] = [:], name = ""
    }

    /// Hand-written because share links often hold characters that URLComponents rejects.
    static func split(_ rest: String) -> Parts {
        var p = Parts()
        var s = rest
        if let i = s.firstIndex(of: "#") {
            p.name = decode(String(s[s.index(after: i)...]))
            s = String(s[..<i])
        }
        if let i = s.firstIndex(of: "?") {
            for pair in s[s.index(after: i)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                p.query[String(kv[0])] = kv.count > 1 ? decode(String(kv[1])) : ""
            }
            s = String(s[..<i])
        }
        if let i = s.lastIndex(of: "@") {
            p.user = decode(String(s[..<i]))
            s = String(s[s.index(after: i)...])
        }
        s = String(s.prefix { $0 != "/" })
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            p.host = String(s[s.index(after: s.startIndex)..<close])
            p.port = String(s[s.index(after: close)...].drop { $0 == ":" })
        } else if let i = s.lastIndex(of: ":") {
            p.host = String(s[..<i])
            p.port = String(s[s.index(after: i)...])
        } else {
            p.host = s
        }
        return p
    }

    static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    public static func decodeBase64(_ text: String) -> String? {
        var s = text.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.hasSuffix("=") { s.removeLast() }
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard !s.isEmpty, let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func normalNetwork(_ s: String?) -> String {
        switch s ?? "" {
        case "", "tcp": "raw"
        case "splithttp": "xhttp"
        case let other: other
        }
    }

    // MARK: - Formats

    static func parseURL(_ link: String, _ kind: ServerKind) -> Server? {
        let p = split(String(link[link.range(of: "://")!.upperBound...]))
        let q = p.query
        // Hysteria2 may list hopping ports after the first one: 443,20000-30000
        let ports = p.port.split(whereSeparator: { $0 == "," || $0 == "-" })
        guard let port = p.port.isEmpty ? 443 : ports.first.flatMap({ Int($0) }) else { return nil }
        var s = Server(kind: kind, name: p.name.isEmpty ? p.host : p.name, address: p.host, port: port, secret: p.user)
        s.sni = q["sni"] ?? q["peer"] ?? ""
        s.alpn = q["alpn"] ?? ""
        s.fingerprint = q["fp"] ?? ""
        s.ech = q["ech"] ?? ""
        s.pinnedCert = q["pcs"] ?? ""
        s.allowInsecure = ["1", "true"].contains((q["allowInsecure"] ?? q["insecure"] ?? "").lowercased())
        if kind == .hysteria2 {
            s.security = "tls"
            s.network = "raw"
            if q["obfs"] == "salamander" || q["obfs"] == nil { s.obfsPassword = q["obfs-password"] ?? "" }
            s.hopPorts = q["mport"] ?? (ports.count > 1 ? p.port : "")
            if let pin = q["pinSHA256"], !pin.isEmpty { s.pinnedCert = pin.replacingOccurrences(of: ":", with: "") }
            return s
        }
        s.security = q["security"] ?? (kind == .trojan ? "tls" : "")
        if s.security == "none" { s.security = "" }
        s.flow = q["flow"] ?? ""
        s.encryption = q["encryption"] ?? ""
        s.publicKey = q["pbk"] ?? ""
        s.shortID = q["sid"] ?? ""
        s.spiderX = q["spx"] ?? ""
        s.mldsa65Verify = q["pqv"] ?? ""
        s.network = normalNetwork(q["type"])
        s.headerType = q["headerType"] ?? ""
        s.host = q["host"] ?? ""
        s.path = q["path"] ?? ""
        s.mode = q["mode"] ?? ""
        s.extra = q["extra"] ?? ""
        s.serviceName = q["serviceName"] ?? ""
        s.authority = q["authority"] ?? ""
        return s
    }

    static func parseVMess(_ link: String, _ body: String) -> Server? {
        guard let json = decodeBase64(body),
              let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            return body.contains("@") ? parseURL(link, .vmess) : nil
        }
        func str(_ k: String) -> String {
            if let s = o[k] as? String { return s }
            if let n = o[k] as? NSNumber { return n.stringValue }
            return ""
        }
        guard let port = Int(str("port")) else { return nil }
        var s = Server(kind: .vmess, name: str("ps").isEmpty ? str("add") : str("ps"), address: str("add"), port: port, secret: str("id"))
        s.method = str("scy")
        s.network = normalNetwork(str("net"))
        s.headerType = str("type")
        s.host = str("host")
        s.path = str("path")
        if s.network == "grpc" {
            s.serviceName = s.path
            s.mode = s.headerType
        }
        s.security = str("tls") == "tls" ? "tls" : ""
        s.sni = str("sni")
        s.alpn = str("alpn")
        s.fingerprint = str("fp")
        s.allowInsecure = ["1", "true"].contains(str("insecure"))
        return s
    }

    static func parseShadowsocks(_ rest: String) -> Server? {
        var p = split(rest)
        if p.user.isEmpty {
            // Old form: everything before the # is base64.
            let end = rest.firstIndex { $0 == "#" || $0 == "?" } ?? rest.endIndex
            guard let plain = decodeBase64(String(rest[..<end])) else { return nil }
            let name = p.name
            p = split(plain)
            p.name = name
        } else if !p.user.contains(":"), let plain = decodeBase64(p.user) {
            p.user = plain
        }
        // Plugins need a separate program that Xray doesn't include.
        guard (p.query["plugin"] ?? "").isEmpty, let colon = p.user.firstIndex(of: ":"), let port = Int(p.port) else { return nil }
        var s = Server(kind: .shadowsocks, name: p.name.isEmpty ? p.host : p.name, address: p.host, port: port,
                       secret: String(p.user[p.user.index(after: colon)...]))
        s.method = String(p.user[..<colon])
        return s
    }
}
