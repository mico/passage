import Foundation

/// Points macOS at Passage and puts the earlier settings back afterwards.
public struct SystemProxy: Sendable {
    public typealias Runner = @Sendable ([String]) throws -> String

    struct Endpoint: Codable, Equatable, Sendable {
        var on = false, host = "", port = 0
    }
    struct Service: Codable, Equatable, Sendable {
        var name: String
        var web = Endpoint(), secure = Endpoint(), socks = Endpoint()
        var autoURL = "", autoURLOn = false, autoDiscovery = false
        var bypass: [String] = []
    }

    private let runner: Runner
    let file: URL
    let isListening: @Sendable (Int) -> Bool

    public init(file: URL, run: @escaping Runner = SystemProxy.networksetup,
                isListening: @escaping @Sendable (Int) -> Bool = { Ports.isListening($0) }) {
        self.file = file
        runner = run
        self.isListening = isListening
    }

    @discardableResult private func run(_ args: [String]) throws -> String { try runner(args) }

    public static let networksetup: Runner = { args in
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/sbin/networksetup")
        p.arguments = args
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw PassageError("macOS didn't allow the proxy change. \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }

    static let bypass = ["localhost", "127.0.0.1", "*.local", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]

    // MARK: - Reading

    static func services(_ text: String) -> [String] {
        // The first line is a note; disabled services start with an asterisk.
        text.split(separator: "\n").dropFirst().map(String.init).filter { !$0.hasPrefix("*") }
    }

    static func fields(_ text: String) -> [String: String] {
        var d: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let i = line.firstIndex(of: ":") else { continue }
            d[String(line[..<i])] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return d
    }

    static func endpoint(_ text: String) -> Endpoint {
        let f = fields(text)
        return Endpoint(on: f["Enabled"] == "Yes", host: f["Server"] ?? "", port: Int(f["Port"] ?? "") ?? 0)
    }

    func read(_ name: String) throws -> Service {
        var s = Service(name: name)
        s.web = Self.endpoint(try run(["-getwebproxy", name]))
        s.secure = Self.endpoint(try run(["-getsecurewebproxy", name]))
        s.socks = Self.endpoint(try run(["-getsocksfirewallproxy", name]))
        let auto = Self.fields(try run(["-getautoproxyurl", name]))
        s.autoURL = auto["URL"].flatMap { $0 == "(null)" ? nil : $0 } ?? ""
        s.autoURLOn = auto["Enabled"] == "Yes"
        s.autoDiscovery = try run(["-getproxyautodiscovery", name]).contains("On")
        let list = try run(["-getproxybypassdomains", name])
        s.bypass = list.contains("There aren't any") ? [] : list.split(separator: "\n").map(String.init)
        return s
    }

    // MARK: - Changing

    public func enable(port: Int) throws {
        let names = Self.services(try run(["-listallnetworkservices"]))
        if saved() == nil {
            // Written before anything changes, so a crash can always be undone.
            let before = Saved(port: port, services: try names.map(read))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(before).write(to: file, options: .atomic)
        }
        do {
            for name in names {
                try run(["-setwebproxy", name, "127.0.0.1", String(port)])
                try run(["-setsecurewebproxy", name, "127.0.0.1", String(port)])
                try run(["-setsocksfirewallproxy", name, "127.0.0.1", String(port)])
                try run(["-setproxybypassdomains", name] + Self.bypass)
                try run(["-setautoproxystate", name, "off"])
                try run(["-setproxyautodiscovery", name, "off"])
            }
        } catch {
            restore()
            throw error
        }
    }

    /// Puts back what was there before. Leaves a service alone if something else has changed it since.
    public func restore() {
        guard let saved = saved() else { return }
        var failed = false
        for old in saved.services {
            guard let now = try? read(old.name) else { continue }   // the service was removed
            let ours = Endpoint(on: true, host: "127.0.0.1", port: saved.port)
            guard now.web == ours || now.secure == ours || now.socks == ours else { continue }
            do { try put(old, port: saved.port) } catch { failed = true }
        }
        if !failed { try? FileManager.default.removeItem(at: file) }
    }

    public var needsRestore: Bool { saved() != nil }

    private func put(_ s: Service, port: Int) throws {
        let kinds = [("web", s.web), ("secureweb", s.secure), ("socksfirewall", s.socks)]
        for (kind, e) in kinds {
            // Another app's local proxy that has since quit would leave the Mac offline.
            let local = ["127.0.0.1", "localhost", "::1"].contains(e.host)
            let usable = e.on && e.port != port && (!local || isListening(e.port))
            if !e.host.isEmpty, e.port > 0, e.port != port { try run(["-set\(kind)proxy", s.name, e.host, String(e.port)]) }
            try run(["-set\(kind)proxystate", s.name, usable ? "on" : "off"])
        }
        try run(["-setproxybypassdomains", s.name] + (s.bypass.isEmpty ? ["Empty"] : s.bypass))
        if !s.autoURL.isEmpty { try run(["-setautoproxyurl", s.name, s.autoURL]) }
        try run(["-setautoproxystate", s.name, s.autoURLOn ? "on" : "off"])
        try run(["-setproxyautodiscovery", s.name, s.autoDiscovery ? "on" : "off"])
    }

    struct Saved: Codable { var port: Int; var services: [Service] }

    func saved() -> Saved? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }
}

public enum Ports {
    static func address(_ port: Int) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return a
    }

    static func with<T>(_ a: sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    public static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return with(address(port)) { connect(fd, $0, $1) } == 0
    }

    /// Asks the system for unused ports, holding them all until every one is known.
    public static func free(_ count: Int) -> [Int] {
        var fds: [Int32] = [], ports: [Int] = []
        defer { fds.forEach { close($0) } }
        for _ in 0..<count {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { break }
            fds.append(fd)
            guard with(address(0), { bind(fd, $0, $1) }) == 0 else { continue }
            var a = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
            }
            ports.append(Int(UInt16(bigEndian: a.sin_port)))
        }
        return ports
    }

    /// The preferred port, or another free one when something already uses it.
    public static func pick(_ preferred: Int) -> Int {
        isListening(preferred) ? (free(1).first ?? preferred + 1) : preferred
    }
}
