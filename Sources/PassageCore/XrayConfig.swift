import Foundation

public enum XrayConfig {
    static let networks: Set<String> = ["raw", "ws", "grpc", "xhttp", "httpupgrade"]

    /// What the bundled rule files contain, so a missing category never stops the core.
    public struct RuleData: Sendable {
        public var sites: Set<String> = []
        public var ips: Set<String> = []
        public init(sites: Set<String> = [], ips: Set<String> = []) {
            self.sites = sites
            self.ips = ips
        }
    }

    /// Every line and service has an outbound of its own, because the core counts bytes per outbound.
    static func tag(viaServer: Bool, _ counted: String = "") -> String {
        (viaServer ? "proxy" : "direct") + (counted.isEmpty ? "" : ":" + counted)
    }

    public static func main(server: Server, routing: Routing, rules data: RuleData, port: Int, metricsPort: Int) -> [String: Any] {
        var rules: [[String: Any]] = [], tags = [tag(viaServer: true), tag(viaServer: false)]
        func add(_ field: String, _ values: [String], viaServer: Bool, _ counted: String = "") {
            guard !values.isEmpty else { return }
            let t = tag(viaServer: viaServer, counted)
            if !tags.contains(t) { tags.append(t) }
            rules.append(["type": "field", "outboundTag": t, field: values])
        }
        func add(_ s: Service, viaServer: Bool) {
            add("domain", s.domains + s.lists.filter(data.sites.contains).map { "geosite:" + $0 }, viaServer: viaServer, s.countedAs)
            add("ip", s.ips, viaServer: viaServer, s.countedAs)
        }
        add("domain", ["full:localhost", "domain:local", "domain:lan", "domain:home.arpa"], viaServer: false, Service.home)
        add("ip", privateRanges, viaServer: false, Service.home)
        var strategy = "AsIs"
        if routing.smart {
            for via in [true, false] {
                let groups = Dictionary(grouping: routing.rules.filter { $0.viaServer == via }) { Service.counting($0.domain) ?? "" }
                for (counted, sites) in groups.sorted(by: { $0.key < $1.key }) {
                    add("domain", sites.map { "domain:" + $0.domain }, viaServer: via, counted)
                }
            }
            // Before the region, because its list also names some of these companies' domains.
            for service in Service.all {
                let via = routing.viaServer(service)
                if service.id == "google" { add(Service.youtube, viaServer: via) }
                add(service, viaServer: via)
            }
            let region = routing.region.lowercased()
            // Only needed when the region is treated differently from the rest.
            let special = !region.isEmpty && routing.regionDirect == routing.restViaServer
            if special {
                var domains = ["domain:" + region]
                if region == "ru" { domains += ["domain:xn--p1ai", "domain:su"] }
                for name in [region, "category-" + region, "geolocation-" + region] where data.sites.contains(name) {
                    domains.append("geosite:" + name)
                    break
                }
                add("domain", domains, viaServer: !routing.regionDirect, Service.country(region))
            }
            for service in Service.counted { add(service, viaServer: routing.restViaServer) }
            if special, data.ips.contains(region) {
                add("ip", ["geoip:" + region], viaServer: !routing.regionDirect, Service.country(region))
                strategy = "IPIfNonMatch"
            }
            if !routing.restViaServer {
                rules.append(["type": "field", "outboundTag": "direct", "network": "tcp,udp"])
            }
        } else {
            for service in [Service.youtube] + Service.all + Service.counted { add(service, viaServer: true) }
        }
        return [
            // The connections are listed for AppMeter, which keeps only the port and the line of each.
            "log": ["loglevel": "warning", "access": "/dev/stdout"],
            // Rereads the site lists from disk, so an update applies without dropping connections.
            "geodata": ["cron": "*/10 * * * *"],
            // Lookups for routing go through the server, so they don't reveal sites to the local network.
            "dns": ["servers": ["https://1.1.1.1/dns-query"], "tag": "dns"],
            "inbounds": [[
                "tag": "local", "listen": "127.0.0.1", "port": port, "protocol": "mixed",
                "settings": ["udp": true],
                "sniffing": ["enabled": true, "destOverride": ["http", "tls"], "routeOnly": true],
            ] as [String: Any]],
            "outbounds": tags.map { t -> [String: Any] in
                t.hasPrefix("proxy") ? outbound(server, tag: t)
                    : ["tag": t, "protocol": "freedom", "settings": ["finalRules": [["action": "allow"]]]]
            },
            "routing": ["domainStrategy": strategy, "rules": [
                ["type": "field", "inboundTag": ["dns"], "outboundTag": "proxy"] as [String: Any],
            ] + rules] as [String: Any],
            "stats": [String: Any](),
            "policy": ["system": ["statsOutboundUplink": true, "statsOutboundDownlink": true]],
            "metrics": ["tag": "metrics", "listen": "127.0.0.1:\(metricsPort)"],
        ]
    }

    /// One local port per server, for testing many servers with a single core.
    public static func tester(_ servers: [(server: Server, port: Int)]) -> [String: Any] {
        [
            "log": ["loglevel": "error"],
            "inbounds": servers.enumerated().map { i, s in
                ["tag": "in\(i)", "listen": "127.0.0.1", "port": s.port, "protocol": "mixed"] as [String: Any]
            },
            "outbounds": servers.enumerated().map { i, s in outbound(s.server, tag: "out\(i)") },
            "routing": ["rules": servers.indices.map { i in
                ["type": "field", "inboundTag": ["in\(i)"], "outboundTag": "out\(i)"] as [String: Any]
            }],
        ]
    }

    static let privateRanges = [
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
        "192.168.0.0/16", "224.0.0.0/4", "::1/128", "fc00::/7", "fe80::/10",
    ]

    static func outbound(_ s: Server, tag: String) -> [String: Any] {
        var settings: [String: Any] = ["address": s.address, "port": s.port]
        var proto = s.kind.rawValue
        switch s.kind {
        case .vless:
            settings["id"] = s.secret
            settings["encryption"] = s.encryption.isEmpty ? "none" : s.encryption
            if !s.flow.isEmpty { settings["flow"] = s.flow }
        case .vmess:
            settings["id"] = s.secret
            settings["security"] = s.method.isEmpty ? "auto" : s.method
        case .trojan:
            settings["password"] = s.secret
        case .shadowsocks:
            settings["password"] = s.secret
            settings["method"] = s.method
        case .hysteria2:
            proto = "hysteria"
            settings["version"] = 2
        }
        return ["tag": tag, "protocol": proto, "settings": settings, "streamSettings": stream(s)]
    }

    static func stream(_ s: Server) -> [String: Any] {
        var o: [String: Any] = ["network": s.network]
        func put(_ d: inout [String: Any], _ k: String, _ v: String) { if !v.isEmpty { d[k] = v } }

        switch s.security {
        case "tls":
            var tls: [String: Any] = [:]
            put(&tls, "serverName", !s.sni.isEmpty ? s.sni : !s.host.isEmpty && s.network != "raw" ? s.host : "")
            put(&tls, "fingerprint", s.kind == .hysteria2 ? "" : s.fingerprint)
            put(&tls, "echConfigList", s.ech)
            put(&tls, "pinnedPeerCertSha256", s.pinnedCert)
            if s.allowInsecure && s.pinnedCert.isEmpty { tls["allowInsecure"] = true }
            let alpn = s.alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if s.kind == .hysteria2 { tls["alpn"] = ["h3"] } else if !alpn.isEmpty { tls["alpn"] = alpn }
            o["security"] = "tls"
            o["tlsSettings"] = tls
        case "reality":
            var r: [String: Any] = ["fingerprint": s.fingerprint.isEmpty ? "chrome" : s.fingerprint, "publicKey": s.publicKey]
            put(&r, "serverName", s.sni)
            put(&r, "shortId", s.shortID)
            put(&r, "spiderX", s.spiderX)
            put(&r, "mldsa65Verify", s.mldsa65Verify)
            o["security"] = "reality"
            o["realitySettings"] = r
        default:
            o["security"] = "none"
        }

        if s.kind == .hysteria2 {
            o["network"] = "hysteria"
            o["hysteriaSettings"] = ["version": 2, "auth": s.secret] as [String: Any]
            var mask: [String: Any] = [:]
            if !s.obfsPassword.isEmpty {
                mask["udp"] = [["type": "salamander", "settings": ["password": s.obfsPassword]] as [String: Any]]
            }
            if !s.hopPorts.isEmpty { mask["quicParams"] = ["udpHop": ["ports": s.hopPorts, "interval": 30] as [String: Any]] }
            if !mask.isEmpty { o["finalmask"] = mask }
            return o
        }

        var t: [String: Any] = [:]
        switch s.network {
        case "ws", "httpupgrade":
            put(&t, "host", s.host)
            put(&t, "path", s.path)
            o[s.network + "Settings"] = t
        case "grpc":
            put(&t, "serviceName", s.serviceName)
            put(&t, "authority", s.authority)
            t["multiMode"] = s.mode == "multi"
            o["grpcSettings"] = t
        case "xhttp":
            put(&t, "host", s.host)
            put(&t, "path", s.path)
            put(&t, "mode", s.mode)
            if let extra = try? JSONSerialization.jsonObject(with: Data(s.extra.utf8)) as? [String: Any] { t["extra"] = extra }
            o["xhttpSettings"] = t
        default:
            if s.headerType == "http" {
                var request: [String: Any] = ["path": [s.path.isEmpty ? "/" : s.path]]
                if !s.host.isEmpty { request["headers"] = ["Host": s.host.split(separator: ",").map(String.init)] }
                o["rawSettings"] = ["header": ["type": "http", "request": request] as [String: Any]]
            }
        }
        return o
    }
}
