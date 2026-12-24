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

/// Keeps a figure per app until Passage quits. Nothing is written to disk.
public final class AppMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: FlowReader?
    private var nettop: Process?
    private var uses: [String: AppUse] = [:]
    private var names: [String: String] = [:]
    /// Which line each connection took, by the app's port.
    private var viaServer: [Int: Bool] = [:]
    private var core = ""

    public init() {}

    public var apps: [AppUse] {
        lock.withLock { uses.values.sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total } }
    }

    func start(port: Int, corePID: Int32) {
        stop()
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/nettop")
        // Endless listings every two seconds, of connections inside this Mac only.
        p.arguments = ["-L", "0", "-s", "2", "-x", "-n", "-m", "tcp", "-t", "loopback", "-J", "bytes_in,bytes_out"]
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
            for line in text.split(separator: "\n") {
                for use in reader?.read(String(line)) ?? [] where !use.process.hasSuffix(core) { add(use) }
            }
        }
    }

    private func add(_ use: FlowReader.Use) {
        let name = names[use.process] ?? Self.name(use.process)
        names[use.process] = name
        var app = uses[name] ?? AppUse(name: name)
        if viaServer[use.port] ?? true { app.server += use.bytes } else { app.direct += use.bytes }
        uses[name] = app
    }

    /// Notes which line a connection took. The core's line also names the site, which is dropped here.
    func note(_ line: String) {
        guard let (port, tag) = Self.connection(line) else { return }
        lock.withLock { viaServer[port] = Ledger.split(tag).viaServer }
    }

    /// "... from 127.0.0.1:57490 accepted //example.com:443 [local >> direct:apple]"
    static func connection(_ line: String) -> (port: Int, tag: String)? {
        guard line.hasSuffix("]"), let from = line.range(of: " from "), let accepted = line.range(of: " accepted "),
              from.upperBound < accepted.lowerBound,
              let port = line[from.upperBound..<accepted.lowerBound].split(separator: ":").last.flatMap({ Int($0) }),
              let tag = line.dropLast().split(whereSeparator: { $0 == " " || $0 == "[" }).last else { return nil }
        return (port, String(tag))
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
