import Foundation

/// Where Passage keeps its files, and where it finds the Xray core.
public struct Paths: Sendable {
    public var home: URL
    /// The core and site lists inside the app, laid out like v2rayN's bin folder. Nil when it was built without them.
    public var bundled: URL?
    public init(home: URL, bundled: URL? = nil) {
        self.home = home
        self.bundled = bundled
    }

    public static var standard: Paths {
        if let custom = ProcessInfo.processInfo.environment["PASSAGE_HOME"] { return Paths(home: URL(filePath: custom), bundled: inApp) }
        return Paths(home: URL.applicationSupportDirectory.appending(path: "Passage"), bundled: inApp)
    }

    private static var inApp: URL? {
        guard let bin = Bundle.main.resourceURL?.appending(path: "bin"),
              FileManager.default.isExecutableFile(atPath: bin.appending(path: "xray/xray").path) else { return nil }
        return bin
    }

    public var data: URL { home.appending(path: "servers.json") }
    public var ledger: URL { home.appending(path: "traffic.json") }
    public var proxyBackup: URL { home.appending(path: "proxy-before.json") }
    public var pid: URL { home.appending(path: "core.pid") }
    public var bin: URL { home.appending(path: "bin") }
    /// Where new site lists wait until they are checked.
    public var newLists: URL { home.appending(path: "new-lists") }
    /// The app's own core comes first and runs from where it is, so updating Passage also updates Xray.
    public var core: URL { bundled?.appending(path: "xray/xray") ?? copiedCore }
    /// The core copied from v2rayN or added by hand, for a Passage built without one.
    var copiedCore: URL { bin.appending(path: "xray") }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Server keys live here, so keep other accounts on this Mac out.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
    }

    public func save(_ value: some Encodable, to file: URL) throws {
        try prepare()
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public func load<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        guard let raw = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: raw) { return value }
        // Set a damaged file aside, so the next save can't wipe out what could still be rescued.
        let aside = file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date.now.timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    /// Copies the site lists out of the app, since they are updated in place. Without a core in the app,
    /// copies both from v2rayN, so removing v2rayN later is safe.
    public func installCore(from sources: [URL] = Paths.v2rayNBins) throws {
        let fm = FileManager.default
        if let bundled {
            try prepare()
            try copyLists(from: [bundled])
            return
        }
        if fm.isExecutableFile(atPath: core.path) { return }
        guard let source = sources.first(where: { fm.isExecutableFile(atPath: $0.appending(path: "xray/xray").path) }) else {
            throw PassageError("Passage needs the Xray core. Put the xray file in \(bin.path), or install v2rayN once so Passage can copy it.")
        }
        try prepare()
        try copyLists(from: sources)
        try fm.copyItem(at: source.appending(path: "xray/xray"), to: core)
    }

    /// Adds only the lists that are missing, so newer ones stay.
    private func copyLists(from sources: [URL]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in RuleLists.files where !fm.fileExists(atPath: bin.appending(path: name).path) {
            if let found = sources.map({ $0.appending(path: name) }).first(where: { fm.fileExists(atPath: $0.path) }) {
                try fm.copyItem(at: found, to: bin.appending(path: name))
            }
        }
    }

    public static var v2rayNBins: [URL] {
        [URL.homeDirectory.appending(path: "Library/Application Support/v2rayN/bin"),
         URL(filePath: "/Applications/v2rayN.app/Contents/MacOS/bin")]
    }

    public func ruleData(region: String, in folder: URL? = nil) -> XrayConfig.RuleData {
        var out = XrayConfig.RuleData(), files: [String: Data] = [:]
        for name in RuleLists.files {
            files[name] = try? Data(contentsOf: (folder ?? bin).appending(path: name), options: .mappedIfSafe)
        }
        func has(_ code: String, in file: String) -> Bool {
            guard let data = files[file] else { return false }
            // Protobuf: field 1, length, then the category name in capitals.
            return data.range(of: Data([0x0A, UInt8(code.utf8.count)] + Array(code.uppercased().utf8) + [0x12])) != nil
        }
        for name in Set(([Service.youtube] + Service.all + Service.counted).flatMap(\.lists)) where has(name, in: "geosite.dat") { out.sites.insert(name) }
        let r = region.lowercased()
        guard !r.isEmpty else { return out }
        for name in [r, "category-" + r, "geolocation-" + r] where has(name, in: "geosite.dat") { out.sites.insert(name) }
        if has(r, in: "geoip.dat") { out.ips.insert(r) }
        return out
    }
}

/// One running copy of Xray. Its configuration goes in through a pipe, so keys never touch the disk.
public final class Core: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var lines: [String] = []
    private var unfinished = Data()
    private var stopping = false
    private let onLine: (@Sendable (String) -> Void)?

    public var pid: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }
    public var log: [String] { lock.withLock { lines } }

    public init(paths: Paths, config: [String: Any], onLine: (@Sendable (String) -> Void)? = nil,
                onExit: (@Sendable () -> Void)? = nil) throws {
        self.onLine = onLine
        let input = Pipe(), output = Pipe()
        process.executableURL = paths.core
        process.arguments = ["run", "-c", "stdin:"]
        process.environment = ["XRAY_LOCATION_ASSET": paths.bin.path, "HOME": NSHomeDirectory()]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            self?.append(data)
        }
        process.terminationHandler = { [weak self] _ in
            guard let self, !self.lock.withLock({ self.stopping }) else { return }
            onExit?()
        }
        let json = try JSONSerialization.data(withJSONObject: config)
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: json)
        try? input.fileHandleForWriting.close()
    }

    /// Text arrives in pieces, so the end waits until its line is complete. No data means there is no more.
    private func append(_ data: Data) {
        let whole = lock.withLock { () -> Data in
            unfinished += data
            let end = data.isEmpty ? unfinished.endIndex : unfinished.lastIndex(of: 0x0A).map { $0 + 1 } ?? unfinished.startIndex
            defer { unfinished = Data(unfinished[end...]) }
            return Data(unfinished[..<end])
        }
        let all = String(decoding: whole, as: UTF8.self).split(separator: "\n").map(String.init)
        // Connections go to the listener only. They would push real messages out of the log, and they name sites.
        let new = all.filter { !AppMeter.isConnection($0) }
        lock.withLock {
            lines.append(contentsOf: new)
            if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        }
        all.forEach { onLine?($0) }
    }

    /// Waits until the core accepts connections, or explains why it stopped.
    public func waitUntilReady(port: Int, seconds: Double = 5) async throws {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            if !process.isRunning {
                try? await Task.sleep(for: .milliseconds(80))
                throw PassageError(Self.explain(log))
            }
            if Ports.isListening(port) {
                // Something else may own the port, in which case this core is about to stop.
                try await Task.sleep(for: .milliseconds(60))
                if process.isRunning { return }
                continue
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw PassageError("The Xray core didn't start in time.")
    }

    public func stop() {
        lock.withLock { stopping = true }
        guard process.isRunning else { return }
        process.terminate()
        let end = Date.now.addingTimeInterval(1.5)
        while process.isRunning, Date.now < end { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    /// Whether the core can load a configuration with the lists in a folder. Starts nothing.
    static func accepts(_ config: [String: Any], core: URL, lists: URL) throws -> Bool {
        let p = Process(), input = Pipe()
        p.executableURL = core
        p.arguments = ["run", "-test", "-c", "stdin:"]
        p.environment = ["XRAY_LOCATION_ASSET": lists.path, "HOME": NSHomeDirectory()]
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let json = try JSONSerialization.data(withJSONObject: config)
        try p.run()
        try? input.fileHandleForWriting.write(contentsOf: json)
        try? input.fileHandleForWriting.close()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    public static func explain(_ log: [String]) -> String {
        let text = log.joined(separator: "\n"), low = text.lowercased()
        if low.contains("allowinsecure") {
            return "This server skips certificate checks, which Xray no longer allows. Ask your provider for a new link."
        }
        if low.contains("address already in use") { return "Another app is using Passage's port. Try connecting again." }
        if low.contains("failed to load geo") || low.contains("geosite") || low.contains("geoip") {
            return "The site lists used by Smart are missing or damaged."
        }
        let last = log.last { $0.contains("Failed") || $0.contains("failed") } ?? log.last ?? "It gave no reason."
        return "Xray can't use this server. " + String(last.suffix(180))
    }

    /// Stops a core left behind by a crash. Only ever touches Passage's own copy.
    public static func stopLeftover(_ paths: Paths) {
        defer { try? FileManager.default.removeItem(at: paths.pid) }
        guard let text = try? String(contentsOf: paths.pid, encoding: .utf8), let pid = Int32(text), pid > 1 else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let running = URL(filePath: String(cString: buffer)).resolvingSymlinksInPath()
        // An earlier version may have started its copied core.
        guard [paths.core, paths.copiedCore].contains(where: { $0.resolvingSymlinksInPath() == running }) else { return }
        kill(pid, SIGTERM)
    }

    /// Reads the core's running byte counts.
    public static func counters(metricsPort: Int) async -> [String: Usage]? {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, _) = try? await session.data(from: URL(string: "http://127.0.0.1:\(metricsPort)/debug/vars")!) else { return nil }
        return parseCounters(data)
    }

    static func parseCounters(_ data: Data) -> [String: Usage]? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let out = (o["stats"] as? [String: Any])?["outbound"] as? [String: [String: Any]] else { return nil }
        return out.mapValues {
            Usage(up: ($0["uplink"] as? NSNumber)?.int64Value ?? 0, down: ($0["downlink"] as? NSNumber)?.int64Value ?? 0)
        }
    }
}

/// Measures many servers at once with one temporary core.
public enum ServerTester {
    public static func run(_ servers: [Server], paths: Paths, page: URL = Probe.page) async -> [String: Int?] {
        guard !servers.isEmpty else { return [:] }
        let pairs = Array(zip(servers, Ports.free(servers.count))).map { (server: $0.0, port: $0.1) }
        guard let first = pairs.first, let core = try? Core(paths: paths, config: XrayConfig.tester(pairs)) else { return [:] }
        defer { core.stop() }
        do { try await core.waitUntilReady(port: first.port) } catch {
            // One bad entry stops the whole core, so split until it is alone.
            if servers.count == 1 { return [servers[0].id: nil] }
            let half = servers.count / 2
            let a = await run(Array(servers[..<half]), paths: paths, page: page)
            let b = await run(Array(servers[half...]), paths: paths, page: page)
            return a.merging(b) { x, _ in x }
        }
        return await withTaskGroup(of: (String, Int?).self) { group in
            var out: [String: Int?] = [:], waiting = pairs[...]
            func next() {
                guard let p = waiting.popFirst() else { return }
                group.addTask {
                    let probe = Probe(port: p.port, url: page)
                    // The first request also sets up the connection, so time the second.
                    guard let warm = await probe.measure() else { return (p.server.id, nil) }
                    return (p.server.id, await probe.measure() ?? warm)
                }
            }
            for _ in 0..<12 { next() }
            for await (id, ms) in group {
                out.updateValue(ms, forKey: id)
                next()
            }
            return out
        }
    }
}
