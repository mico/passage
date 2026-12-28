import Foundation

/// What one app sent and received through Passage since it opened.
public struct AppUse: Identifiable, Equatable, Sendable {
    public let name: String
    public var server: Int64 = 0
    public var direct: Int64 = 0
    /// Bytes per second just now.
    public var speed: Int64 = 0
    public var id: String { name }
    public var total: Int64 { server + direct }
}

/// What one site used since Passage opened.
public struct SiteUse: Identifiable, Equatable, Sendable {
    /// Like "example.com", or a bare address when the app gave no name.
    public let name: String
    public var server: Int64 = 0
    public var direct: Int64 = 0
    var byApp: [String: Int64] = [:]
    public var id: String { name }
    public var total: Int64 { server + direct }
    /// The apps that used it, largest first.
    public var apps: [String] { byApp.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key) }

    /// "cdn.assets.example.co.uk" belongs to "example.co.uk". Bare addresses stay whole.
    static func name(host: String) -> String {
        let host = host.lowercased()
        let parts = host.split(separator: ".")
        guard parts.count > 2, !host.contains(":"), let last = parts.last, !last.allSatisfy(\.isNumber) else { return host }
        let shared: Set<Substring> = ["co", "com", "net", "org", "gov", "edu", "ac"]
        return parts.suffix(last.count == 2 && shared.contains(parts[parts.count - 2]) ? 3 : 2).joined(separator: ".")
    }
}

/// Works out bytes per app from nettop's running totals.
///
/// nettop lists every process with its open connections, and keeps a process's total after a connection closes.
/// So the open connections say what goes to Passage, and the total supplies what was missed at the end of each.
struct FlowReader {
    struct Use: Equatable {
        var process: String
        /// The app's end of the connection, which the core's log also names.
        var port: Int
        var bytes: Int64
    }

    private struct Row {
        var total: Int64 = 0
        var passage: [Int: Int64] = [:]
        var other: [String: Int64] = [:]
        var unlisted: Int64 { total - passage.values.reduce(0, +) - other.values.reduce(0, +) }
        /// Also talks to something else on this Mac, so leftovers can't be told apart.
        var mixed = false
        var lastPort: Int?
    }

    let remote: String
    private var known: [String: Row] = [:]
    private var rows: [String: Row] = [:]
    private var current: String?
    private var started = false
    private var baseline = true

    init(port: Int) { remote = "127.0.0.1:\(port)" }

    /// Takes one line. A heading starts the next listing, which completes the one before it.
    mutating func read(_ line: String) -> [Use] {
        if line.hasPrefix(",") {
            defer { rows = [:]; current = nil; started = true }
            return started ? finish() : []
        }
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return [] }
        let count = Int64(parts[parts.count - 3]), sent = Int64(parts[parts.count - 2])
        let name = parts[..<(parts.count - 3)].joined(separator: ",")
        if line.hasPrefix("tcp4 ") || line.hasPrefix("tcp6 ") {
            guard let count, let sent, let current, let ends = name.dropFirst(5).range(of: "<->") else { return [] }
            let here = name[..<ends.lowerBound], there = name[ends.upperBound...]
            if there == remote, let port = here.split(separator: ":").last.flatMap({ Int($0) }) {
                rows[current]?.passage[port] = count + sent
            } else if !there.hasPrefix("*") {
                rows[current]?.other[name] = count + sent
            }
        } else if let count, let sent {
            current = name
            rows[name] = Row(total: count + sent)
        }
        return []
    }

    private mutating func finish() -> [Use] {
        var out: [Use] = []
        for (process, var now) in rows {
            var before = known[process] ?? Row()
            if now.total < before.total { before = Row() }
            now.mixed = before.mixed || !now.other.isEmpty
            now.lastPort = now.passage.keys.max() ?? before.lastPort
            if !baseline {
                for (port, bytes) in now.passage where bytes > before.passage[port] ?? 0 {
                    out.append(Use(process: process, port: port, bytes: bytes - (before.passage[port] ?? 0)))
                }
                let closed = before.passage.filter { now.passage[$0.key] == nil }
                let rest = now.unlisted - before.unlisted - closed.values.reduce(0, +)
                if rest > 0, !now.mixed, let port = closed.max(by: { $0.value < $1.value })?.key ?? now.lastPort {
                    out.append(Use(process: process, port: port, bytes: rest))
                }
            }
            known[process] = now
        }
        baseline = false
        return out
    }
}

/// Keeps a figure per app and per site until Passage quits. Nothing is written to disk.
public final class AppMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: FlowReader?
    /// The script tool, with nettop as its child.
    private(set) var nettop: Process?
    private(set) var listings = 0
    private var uses: [String: AppUse] = [:]
    private var names: [String: String] = [:]
    /// Where each connection went, by the app's port.
    private var routes: [Int: (viaServer: Bool, service: String, site: String)] = [:]
    /// Service id -> site -> use.
    private var siteUses: [String: [String: SiteUse]] = [:]
    private var core = ""

    public init() {}

    public var apps: [AppUse] {
        lock.withLock { uses.values.sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total } }
    }

    /// The sites behind each service's figure, by service id, largest first.
    public var sites: [String: [SiteUse]] {
        lock.withLock { siteUses.mapValues { $0.values.sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total } } }
    }

    /// A process given as `only` limits the listings to it, for tests.
    func start(port: Int, corePID: Int32, only: Int32? = nil) {
        stop()
        let p = Process(), out = Pipe()
        // Into a pipe, nettop holds its listings back until it has 16 KB, which takes minutes on a quiet Mac.
        // script gives it a terminal, where each listing comes at once, and takes it along when Passage goes away.
        p.executableURL = URL(filePath: "/usr/bin/script")
        // Endless listings every two seconds, of connections inside this Mac only.
        p.arguments = ["-q", "/dev/null", "/usr/bin/nettop", "-L", "0", "-s", "2", "-x", "-n", "-m", "tcp", "-t", "loopback",
                       "-J", "bytes_in,bytes_out"] + (only.map { ["-p", "\($0)"] } ?? [])
        // nettop watches its input for keys. An empty one, like /dev/null, keeps it spinning on a full core.
        p.standardInput = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        lock.withLock {
            reader = FlowReader(port: port)
            core = ".\(corePID)"
            nettop = p
        }
        var rest = Data()
        out.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
            let data = h.availableData
            guard !data.isEmpty, let self, let p else { h.readabilityHandler = nil; return }
            rest += data
            guard let end = rest.lastIndex(of: 0x0A) else { return }
            let text = String(decoding: rest[..<end], as: UTF8.self)
            rest = Data(rest[(end + 1)...])
            self.take(text, from: p)
        }
        do { try p.run() } catch { stop() }
    }

    func stop() {
        let old = lock.withLock { () -> Process? in
            defer { nettop = nil; reader = nil }
            return nettop
        }
        if let old, old.isRunning { old.terminate() }
    }

    private func take(_ text: String, from source: Process) {
        lock.withLock {
            guard nettop === source else { return }
            // A terminal ends lines with a return and a newline, which Swift takes as one character.
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix(",") { listings += 1 }
                for use in reader?.read(String(line)) ?? [] where !use.process.hasSuffix(core) { add(use) }
            }
        }
    }

    private func add(_ use: FlowReader.Use) {
        let name = names[use.process] ?? Self.name(use.process)
        names[use.process] = name
        var app = uses[name] ?? AppUse(name: name)
        let route = routes[use.port]
        if route?.viaServer ?? true { app.server += use.bytes } else { app.direct += use.bytes }
        uses[name] = app
        guard let route else { return }
        var site = siteUses[route.service]?[route.site] ?? SiteUse(name: route.site)
        if route.viaServer { site.server += use.bytes } else { site.direct += use.bytes }
        site.byApp[name, default: 0] += use.bytes
        siteUses[route.service, default: [:]][route.site] = site
    }

    /// Notes where a connection went. Sites stay in memory, and never reach the log or the disk.
    func note(_ line: String) {
        guard let (port, host, tag) = Self.connection(line) else { return }
        let (viaServer, service) = Ledger.split(tag)
        lock.withLock { routes[port] = (viaServer, service, SiteUse.name(host: host)) }
    }

    /// "... from 127.0.0.1:57490 accepted //example.com:443 [local >> direct:apple]"
    static func connection(_ line: String) -> (port: Int, host: String, tag: String)? {
        guard line.hasSuffix("]"), let from = line.range(of: " from "), let accepted = line.range(of: " accepted "),
              from.upperBound < accepted.lowerBound,
              let port = line[from.upperBound..<accepted.lowerBound].split(separator: ":").last.flatMap({ Int($0) }),
              let tag = line.dropLast().split(whereSeparator: { $0 == " " || $0 == "[" }).last else { return nil }
        return (port, host(line[accepted.upperBound...].prefix { $0 != " " }), String(tag))
    }

    /// The host in "//example.com:443", "tcp:example.com:80", "http://example.com/page" or "tcp:[2606:4700::1]:443".
    private static func host(_ target: Substring) -> String {
        var s = target
        if let slashes = s.range(of: "//") { s = s[slashes.upperBound...].prefix { $0 != "/" && $0 != "?" } }
        else if let colon = s.firstIndex(of: ":") { s = s[s.index(after: colon)...] }
        if s.hasPrefix("[") { return String(s.dropFirst().prefix { $0 != "]" }) }
        if let colon = s.lastIndex(of: ":"), s[s.index(after: colon)...].allSatisfy(\.isNumber) { s = s[..<colon] }
        return String(s)
    }

    /// Whether a line only reports a connection, including the core's own lookups and ones it turned away.
    /// Real messages have a level in brackets, like "[Warning] ".
    static func isConnection(_ line: String) -> Bool {
        line.contains(" from ") && (line.contains(" accepted ") || line.contains(" rejected ")) && !line.contains("] ")
    }

    /// "Google Chrome H.22953" is cut short by nettop, so the real name comes from the process while it runs.
    static func name(_ process: String) -> String {
        let dot = process.lastIndex(of: ".") ?? process.endIndex
        let short = String(process[..<dot])
        guard dot < process.endIndex, let pid = Int32(process[process.index(after: dot)...]) else { return short }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return short }
        return name(path: String(cString: buffer))
    }

    static func name(path: String) -> String {
        if path.contains("com.apple.WebKit.Networking") { return "Safari and web views" }
        let parts = path.split(separator: "/")
        // The outermost app, so helpers count towards the app they belong to.
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return parts.last.map(String.init) ?? path }
        let info = Bundle(path: "/" + parts[...i].joined(separator: "/"))?.infoDictionary
        let title = (info?["CFBundleDisplayName"] ?? info?["CFBundleName"]) as? String
        return title.flatMap { $0.isEmpty ? nil : $0 } ?? String(parts[i].dropLast(4))
    }
}
