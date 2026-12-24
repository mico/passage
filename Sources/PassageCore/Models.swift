import CryptoKit
import Foundation

public enum ServerKind: String, Codable, Sendable, CaseIterable {
    case vless, vmess, trojan, shadowsocks, hysteria2

    public var title: String {
        switch self {
        case .vless: "VLESS"
        case .vmess: "VMess"
        case .trojan: "Trojan"
        case .shadowsocks: "Shadowsocks"
        case .hysteria2: "Hysteria2"
        }
    }
}

public struct Server: Codable, Identifiable, Hashable, Sendable {
    public var kind: ServerKind
    public var name: String
    public var address: String
    public var port: Int
    /// UUID for VLESS and VMess, password for everything else.
    public var secret: String

    public var method = ""        // Shadowsocks cipher or VMess security
    public var flow = ""
    public var encryption = ""    // VLESS encryption
    public var network = "raw"
    public var security = ""      // "", "tls" or "reality"
    public var sni = ""
    public var alpn = ""
    public var fingerprint = ""
    public var publicKey = ""
    public var shortID = ""
    public var spiderX = ""
    public var mldsa65Verify = ""
    public var ech = ""
    public var pinnedCert = ""
    public var allowInsecure = false
    public var headerType = ""
    public var host = ""
    public var path = ""
    public var mode = ""          // gRPC or XHTTP mode
    public var extra = ""         // XHTTP extra JSON
    public var serviceName = ""
    public var authority = ""
    public var obfsPassword = ""  // Hysteria2 Salamander
    public var hopPorts = ""      // Hysteria2 port hopping

    public var subscriptionID: String?

    public init(kind: ServerKind, name: String, address: String, port: Int, secret: String) {
        self.kind = kind
        self.name = name
        self.address = address
        self.port = port
        self.secret = secret
    }

    /// Stable across subscription updates and renames, so traffic totals stay with the server.
    public var id: String {
        let parts = [kind.rawValue, address.lowercased(), String(port), secret, network, path, serviceName, sni]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

public struct Subscription: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Empty for the group that holds servers added by hand.
    public var url: String
    public var userAgent = ""
    public var updated: Date?

    // Reported by the provider in the subscription-userinfo header.
    public var reportedUsed: Int64?
    public var reportedTotal: Int64?
    public var expires: Date?

    /// Typed in by the user when the provider reports nothing.
    public var manualLimit: Int64?

    public init(id: String = UUID().uuidString, name: String, url: String) {
        self.id = id
        self.name = name
        self.url = url
    }
}

public struct SiteRule: Codable, Hashable, Identifiable, Sendable {
    public var domain: String
    public var viaServer: Bool
    public var id: String { domain }
    public init(domain: String, viaServer: Bool) {
        self.domain = domain
        self.viaServer = viaServer
    }

    /// Accepts "https://www.example.com/page" as well as "example.com".
    public static func cleanDomain(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" })
        if s.hasPrefix("*.") { s.removeFirst(2) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        guard s.contains("."), !s.hasPrefix("."), !s.hasSuffix("."),
              s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return s
    }
}

public struct Routing: Codable, Hashable, Sendable {
    /// Smart follows the site choices below. Otherwise everything but the home network uses the server.
    public var smart = true
    public var rules: [SiteRule] = []
    /// ISO region whose sites go direct in Smart, or empty.
    public var region = ""
    public var regionDirect = true
    public var restViaServer = true
    /// Services the user moved to the other line, by `Service.id`.
    public var movedServices: Set<String> = []
    public init() {}

    public func viaServer(_ service: Service) -> Bool { service.viaServer != movedServices.contains(service.id) }

    public mutating func move(_ service: Service) { movedServices.formSymmetricDifference([service.id]) }

    /// Files saved by earlier versions lack the newer fields, and must still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        smart = try c.decodeIfPresent(Bool.self, forKey: .smart) ?? smart
        rules = try c.decodeIfPresent([SiteRule].self, forKey: .rules) ?? rules
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? region
        regionDirect = try c.decodeIfPresent(Bool.self, forKey: .regionDirect) ?? regionDirect
        restViaServer = try c.decodeIfPresent(Bool.self, forKey: .restViaServer) ?? restViaServer
        movedServices = try c.decodeIfPresent(Set<String>.self, forKey: .movedServices) ?? movedServices
    }
}

public struct AppData: Codable, Sendable {
    public var servers: [Server] = []
    public var subscriptions: [Subscription] = []
    public var selected: String?
    public var routing = Routing()
    /// Monthly limits typed in for single servers, by server id.
    public var limits: [String: Int64] = [:]
    public init() {}
}

public struct PassageError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
