import Foundation

public enum SubscriptionClient {
    public struct Info: Equatable, Sendable {
        public var used: Int64?
        public var total: Int64?
        public var expires: Date?
    }

    /// "upload=1; download=2; total=3; expire=4"
    public static func parseInfo(_ header: String) -> Info {
        var v: [String: Int64] = [:]
        for part in header.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, let n = Double(kv[1]), n.isFinite, abs(n) < 9e18 { v[kv[0].lowercased()] = Int64(n) }
        }
        var info = Info()
        if v["upload"] != nil || v["download"] != nil { info.used = (v["upload"] ?? 0) + (v["download"] ?? 0) }
        // Zero means unlimited, or no end date.
        if let t = v["total"], t > 0 { info.total = t }
        if let e = v["expire"], e > 0 { info.expires = Date(timeIntervalSince1970: Double(e)) }
        return info
    }

    static func title(_ header: String?) -> String? {
        guard var t = header, !t.isEmpty else { return nil }
        if t.hasPrefix("base64:") { t = LinkParser.decodeBase64(String(t.dropFirst(7))) ?? "" }
        return t.isEmpty ? nil : t
    }

    public static func fetch(_ sub: Subscription, session: URLSession = .shared) async throws -> (Subscription, LinkParser.Result) {
        guard let url = URL(string: sub.url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw PassageError("\(sub.name) has an address that isn't a web link.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(sub.userAgent.isEmpty ? "Passage/1.0" : sub.userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            throw PassageError("Couldn't reach \(sub.name). \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PassageError("\(sub.name) answered with an error (\((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let list = LinkParser.parseList(String(decoding: data, as: UTF8.self))
        guard !list.servers.isEmpty else { throw PassageError("\(sub.name) has no servers Passage can use.") }
        var new = sub
        new.updated = .now
        if let h = http.value(forHTTPHeaderField: "subscription-userinfo") {
            let info = parseInfo(h)
            new.reportedUsed = info.used
            new.reportedTotal = info.total
            new.expires = info.expires
        }
        if sub.name.isEmpty { new.name = title(http.value(forHTTPHeaderField: "profile-title")) ?? url.host() ?? "Subscription" }
        return (new, list)
    }
}
