import Foundation
import Network
import Observation

@MainActor @Observable
public final class AppModel {
    public enum Phase: Equatable, Sendable { case off, checking, on }

    public struct Event: Identifiable, Sendable {
        public let id = UUID()
        public let date = Date.now
        public let text: String
    }

    // MARK: State the interface shows

    public private(set) var data = AppData()
    public private(set) var ledger = Ledger()
    public private(set) var phase = Phase.off
    public private(set) var quality = Quality()
    /// Whether the Mac's own internet answers without the server. Nil when not checked.
    public private(set) var ownInternet: Bool?
    public private(set) var speed = Usage()
    public private(set) var directSpeed = Usage()
    /// Bytes per second on both lines together, by service id. Only the ones in use.
    public private(set) var serviceSpeed: [String: Int64] = [:]
    /// What each app used since Passage opened, largest first.
    public private(set) var apps: [AppUse] = []
    /// The sites behind each service since Passage opened, by service id. Never saved.
    public private(set) var sites: [String: [SiteUse]] = [:]
    /// Recent test results per server, newest last.
    public private(set) var tests: [String: [Check]] = [:]
    public private(set) var isTesting = false
    public private(set) var isUpdating = false
    public private(set) var isUpdatingLists = false
    /// When the site lists used by Smart were last known to be current.
    public private(set) var listsUpdated: Date?
    public private(set) var events: [Event] = []
    /// The last thing that went wrong, in plain words.
    public var problem: String?

    // MARK: Private

    public let paths: Paths
    private let proxy: SystemProxy
    private let changesSystemProxy: Bool
    private let page: URL
    private let listSources: [URL]
    private let meter = AppMeter()
    @ObservationIgnored private var lastListTry = Date.distantPast
    @ObservationIgnored private var core: Core?
    /// Proxy changes run strictly one after another, so a late "on" can never follow an "off".
    @ObservationIgnored private let proxyQueue = DispatchQueue(label: "passage.proxy")
    /// True from the moment macOS is asked to use Passage until it is asked to stop.
    @ObservationIgnored private var live = false
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var port = 0
    @ObservationIgnored private var metricsPort = 0
    @ObservationIgnored private var deltas: [String: CounterDelta] = [:]
    @ObservationIgnored private var lastPoll = Date.now
    @ObservationIgnored private var lastSave = Date.now
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var updater: Task<Void, Never>?
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var lastTest = Date.distantPast
    @ObservationIgnored private var probe: Probe?
    @ObservationIgnored private let monitor = NWPathMonitor()

    public static let preferredPort = 17890

    public init(paths: Paths = .standard, proxy: SystemProxy? = nil, page: URL = Probe.page,
                changesSystemProxy: Bool = ProcessInfo.processInfo.environment["PASSAGE_NO_SYSTEM_PROXY"] == nil,
                listSources: [URL] = RuleLists.sources) {
        self.paths = paths
        self.listSources = listSources
        listsUpdated = RuleLists.date(paths)
        self.proxy = proxy ?? SystemProxy(file: paths.proxyBackup, helper: AdminHelper())
        self.page = page
        self.changesSystemProxy = changesSystemProxy
        let existed = FileManager.default.fileExists(atPath: paths.data.path)
        if let saved = paths.load(AppData.self, from: paths.data) { data = saved } else {
            data.routing.region = Locale.current.region?.identifier ?? ""
            if existed { problem = "Your saved servers couldn't be read. Passage kept the old file and started fresh." }
        }
        ledger = paths.load(Ledger.self, from: paths.ledger) ?? Ledger()
    }

    /// Call once at launch: cleans up after a crash and starts updating subscriptions.
    public func start() {
        Core.stopLeftover(paths)
        if changesSystemProxy, proxy.needsRestore {
            proxy.restore()
            note("Put your proxy settings back after Passage closed unexpectedly.")
        }
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .on else { return }
                await self.check()
            }
        }
        monitor.start(queue: .global())
        updater = Task { [weak self] in
            while !Task.isCancelled {
                await self?.updateSubscriptions(olderThan: 12 * 3600)
                await self?.updateLists(olderThan: 7 * 86400)
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    /// Call before quitting. Runs to completion so nothing is left pointing at a closed port.
    public func shutdown() {
        generation += 1
        loops.forEach { $0.cancel() }
        updater?.cancel()
        if changesSystemProxy { proxyQueue.sync { proxy.restore() } }
        live = false
        meter.stop()
        core?.stop()
        core = nil
        try? FileManager.default.removeItem(at: paths.pid)
        saveLedger()
    }

    // MARK: Derived

    public var level: Level { phase == .on ? quality.level : .off }

    public var selected: Server? {
        data.servers.first { $0.id == data.selected } ?? data.servers.first
    }

    public func name(_ id: String) -> String { data.servers.first { $0.id == id }?.name ?? "" }

    public func servers(in subscription: String?) -> [Server] { data.servers.filter { $0.subscriptionID == subscription } }

    public func scores(for server: Server) -> [Int] {
        if server.id == selected?.id, phase == .on { return quality.checks.suffix(6).map(\.score) }
        return (tests[server.id] ?? []).suffix(6).map(\.score)
    }

    public func delay(for server: Server) -> Int? {
        if server.id == selected?.id, phase == .on { return quality.delay }
        return tests[server.id]?.last?.ms
    }

    public func level(for server: Server) -> Level {
        if server.id == selected?.id, phase == .on { return quality.level }
        guard let last = tests[server.id]?.last else { return .off }
        guard let ms = last.ms else { return .lost }
        return ms <= 200 ? .good : ms <= 450 ? .fair : .poor
    }

    /// The fastest other server that answered recently.
    public var replacement: Server? {
        data.servers.filter { $0.id != selected?.id }.compactMap { s -> (Server, Int)? in
            guard let last = tests[s.id]?.last, let ms = last.ms, last.date > .now.addingTimeInterval(-600) else { return nil }
            return (s, ms)
        }.min { $0.1 < $1.1 }?.0
    }

    /// The server's own limit when it has one, otherwise its subscription's.
    public func allowance(for server: Server) -> Allowance? {
        if let limit = data.limits[server.id] {
            return Allowance(limit: limit, used: ledger.usage(server.id, .month).total, fromProvider: false)
        }
        return data.subscriptions.first { $0.id == server.subscriptionID }.flatMap(allowance)
    }

    public func allowance(for sub: Subscription) -> Allowance? {
        let since = ledger.sinceReport[sub.id] ?? 0
        if let total = sub.reportedTotal {
            return Allowance(limit: total, used: (sub.reportedUsed ?? 0) + since, fromProvider: true)
        }
        guard let limit = sub.manualLimit else { return nil }
        return Allowance(limit: limit, used: sub.reportedUsed.map { $0 + since } ?? counted(sub, .month), fromProvider: sub.reportedUsed != nil)
    }

    public func counted(_ sub: Subscription, _ period: Period) -> Int64 {
        servers(in: sub.id).reduce(0) { $0 + ledger.usage($1.id, period).total }
    }

    // MARK: Connecting

    public func toggle() {
        if phase == .off { connect() } else { disconnect() }
    }

    public func connect(to server: Server? = nil) {
        guard let server = server ?? selected else { return }
        restarts = 0
        data.selected = server.id
        save()
        generation += 1
        phase = .checking
        problem = nil
        let mine = generation
        Task { await bringUp(server, mine) }
    }

    private func bringUp(_ server: Server, _ mine: Int) async {
        guard mine == generation else { return }
        let wasOn = live
        problem = nil
        phase = .checking
        note("Checking \(server.name).")
        await stopCore()
        guard mine == generation else { return }
        quality.clear()
        ownInternet = nil
        do {
            try paths.installCore()
            listsUpdated = RuleLists.date(paths)
            // Keep the same port while connected, since macOS already points at it.
            if !wasOn || port == 0 { port = Ports.pick(Self.preferredPort) }
            do { try await startCore(server, mine) } catch {
                // Another app may have taken the port since it was picked. Not possible to move while
                // connected, because macOS already points at it.
                guard mine == generation, !wasOn, core?.log.contains(where: { $0.contains("address already in use") }) == true else { throw error }
                await stopCore()
                guard mine == generation else { return }
                port = Ports.free(1).first ?? port + 1
                try await startCore(server, mine)
            }
            guard mine == generation else { return }

            let probe = Probe(port: port, url: page)
            self.probe = probe
            var ms: Int?
            for _ in 0..<2 where ms == nil { ms = await probe.measure() }
            guard mine == generation else { return }
            if ms == nil, !wasOn {
                ownInternet = await Probe(port: nil, url: Probe.direct).measure() != nil
                guard mine == generation else { return }
                throw PassageError(ownInternet == false
                    ? "Your own internet isn't answering, so \(server.name) couldn't be checked."
                    : "\(server.name) didn't answer. Your Mac is still using its normal connection.")
            }
            // The second request leaves out connection setup, so it is the fair first reading.
            quality.add(Check(ms: ms == nil ? nil : await probe.measure() ?? ms))
            guard mine == generation else { return }
            if !wasOn, changesSystemProxy {
                live = true
                try await onProxyQueue { [proxy, port] in try proxy.enable(port: port) }
                guard mine == generation else { return }
            }
            live = true
            phase = .on
            note(ms == nil ? "\(server.name) isn't answering." : "Connected through \(server.name).")
            startLoops(mine)
        } catch is CancellationError {
        } catch {
            guard mine == generation else { return }
            problem = error.localizedDescription
            note(error.localizedDescription)
            phase = .off
            await restoreProxy()
            guard mine == generation else { return }
            await stopCore()
        }
    }

    private func startCore(_ server: Server, _ mine: Int) async throws {
        metricsPort = Ports.free(1).first ?? port + 1
        let config = XrayConfig.main(server: server, routing: data.routing, rules: paths.ruleData(region: data.routing.region),
                                     port: port, metricsPort: metricsPort)
        let new = try Core(paths: paths, config: config, onLine: { [meter] in meter.note($0) }, onExit: { [weak self] in
            Task { @MainActor in self?.coreStopped(mine) }
        })
        core = new
        selectedForCounting = server
        lastPoll = .now
        try? String(new.pid).write(to: paths.pid, atomically: true, encoding: .utf8)
        try await new.waitUntilReady(port: port)
    }

    public func disconnect() {
        generation += 1
        phase = .off
        speed = Usage()
        directSpeed = Usage()
        serviceSpeed = [:]
        for i in apps.indices { apps[i].speed = 0 }
        problem = nil
        note("Disconnected.")
        live = false
        let mine = generation
        Task {
            // Settings first, so nothing is sent to a port that has just closed.
            await restoreProxy()
            // A new connection may have started meanwhile. It stops the old core itself.
            guard mine == generation else { return }
            await stopCore()
            saveLedger()
        }
    }

    private func restoreProxy() async {
        live = false
        guard changesSystemProxy else { return }
        try? await onProxyQueue { [proxy] in proxy.restore() }
    }

    private func onProxyQueue(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            proxyQueue.async { c.resume(with: Swift.Result { try work() }) }
        }
    }

    private func stopCore() async {
        loops.forEach { $0.cancel() }
        loops = []
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        meter.stop()
        guard let old = core else { return }
        core = nil
        await countTraffic(from: selectedForCounting)
        await Task.detached { old.stop() }.value
        try? FileManager.default.removeItem(at: paths.pid)
        deltas = [:]
        probe = nil
    }

    /// The server the running core was started with.
    @ObservationIgnored private var selectedForCounting: Server?

    private func coreStopped(_ mine: Int) {
        guard mine == generation, phase == .on, let server = selected else { return }
        guard restarts < 3 else {
            problem = "The Xray core keeps stopping, so Passage disconnected. The log may say why."
            generation += 1
            phase = .off
            note(problem!)
            Task { await restoreProxy(); await stopCore() }
            return
        }
        restarts += 1
        note("The Xray core stopped. Starting it again.")
        generation += 1
        let next = generation
        Task { await bringUp(server, next) }
    }

    private func startLoops(_ mine: Int) {
        if let core { meter.start(port: port, corePID: core.pid) }
        // Keeps checks on time while Passage has no window open.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Checking the connection")
        loops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, mine == self.generation else { return }
                    await self.countTraffic(from: self.selectedForCounting)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled, let self, mine == self.generation else { return }
                    await self.check()
                }
            },
        ]
    }

    private func check() async {
        guard let probe else { return }
        let mine = generation, before = quality.level
        let ms = await probe.measure()
        guard mine == generation, phase == .on else { return }
        quality.add(Check(ms: ms))
        let now = quality.level
        if now == .good {
            ownInternet = nil
        } else {
            ownInternet = await Probe(port: nil, url: Probe.direct).measure() != nil
            guard mine == generation else { return }
        }
        if now != before, let server = selected {
            note(now == .lost ? "\(server.name) stopped answering." : "\(server.name) is now \(now.word.lowercased()).")
        }
        if now == .poor || now == .lost, ownInternet != false, Date.now.timeIntervalSince(lastTest) > 120 {
            await testAll(includingCurrent: false)
        }
    }

    private func countTraffic(from server: Server?) async {
        guard metricsPort > 0, let server, let all = await Core.counters(metricsPort: metricsPort) else { return }
        let seconds = max(0.5, Date.now.timeIntervalSince(lastPoll))
        lastPoll = .now
        func rate(_ u: Usage) -> Usage { Usage(up: Int64(Double(u.up) / seconds), down: Int64(Double(u.down) / seconds)) }
        var used = Usage(), direct = Usage(), active: [String: Int64] = [:]
        for (tag, now) in all {
            let use = deltas[tag, default: CounterDelta()].update(now)
            guard use.total > 0 else { continue }
            let (viaServer, id) = Ledger.split(tag)
            if viaServer { used += use } else { direct += use }
            active[id, default: 0] += rate(use).total
            ledger.add(use, tag: tag)
        }
        ledger.add(used, server: server.id, subscription: server.subscriptionID)
        if phase == .on {
            speed = rate(used)
            directSpeed = rate(direct)
            serviceSpeed = active
            sites = meter.sites
            let before = Dictionary(uniqueKeysWithValues: apps.map { ($0.name, $0.total) })
            apps = meter.apps.map { app in
                var app = app
                app.speed = Int64(Double(app.total - (before[app.name] ?? 0)) / seconds)
                return app
            }
        }
        if Date.now.timeIntervalSince(lastSave) > 30 { saveLedger() }
    }

    // MARK: Testing

    public func testAll(includingCurrent: Bool = true) async {
        guard !isTesting else { return }
        isTesting = true
        defer { isTesting = false }
        lastTest = .now
        do { try paths.installCore() } catch { problem = error.localizedDescription; return }
        let list = data.servers.filter { includingCurrent || $0.id != selected?.id }
        let results = await ServerTester.run(list, paths: paths, page: page)
        for (id, ms) in results { tests[id] = Array((tests[id] ?? []).suffix(9)) + [Check(ms: ms)] }
    }

    public func useFastest() async {
        await testAll()
        let best = data.servers.compactMap { s in tests[s.id]?.last?.ms.map { (s, $0) } }.min { $0.1 < $1.1 }
        if let best {
            if best.0.id != selected?.id || phase == .off { connect(to: best.0) }
        } else {
            problem = "None of your servers answered."
        }
    }

    // MARK: Changing things

    public func setRouting(_ change: (inout Routing) -> Void) {
        let old = data.routing
        change(&data.routing)
        guard old != data.routing else { return }
        save()
        if phase != .off, let server = selected {
            generation += 1
            let mine = generation
            Task { await bringUp(server, mine) }
        }
    }

    public func setLimit(_ bytes: Int64?, server id: String) {
        data.limits[id] = bytes
        save()
    }

    public func setLimit(_ bytes: Int64?, subscription id: String) {
        guard let i = data.subscriptions.firstIndex(where: { $0.id == id }) else { return }
        data.subscriptions[i].manualLimit = bytes
        save()
    }

    public func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = data.servers.firstIndex(where: { $0.id == id }) else { return }
        data.servers[i].name = name
        save()
    }

    public func remove(server id: String) {
        if id == selected?.id, phase != .off { disconnect() }
        data.servers.removeAll { $0.id == id }
        data.limits[id] = nil
        if data.selected == id { data.selected = nil }
        save()
    }

    public func remove(subscription id: String) {
        if selected?.subscriptionID == id, phase != .off { disconnect() }
        data.servers.removeAll { $0.subscriptionID == id }
        data.subscriptions.removeAll { $0.id == id }
        save()
    }

    /// Adds share links, or a subscription when the text is a single web address. Returns what happened.
    public func add(_ text: String) async throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["http://", "https://"].contains(where: { text.lowercased().hasPrefix($0) }), !text.contains(where: \.isWhitespace) {
            if data.subscriptions.contains(where: { $0.url == text }) { throw PassageError("You already have this subscription.") }
            let (sub, list) = try await SubscriptionClient.fetch(Subscription(name: "", url: text))
            data.subscriptions.append(sub)
            merge(list.servers, into: sub.id)
            save()
            return Self.summary(list.servers.count, list.skipped, from: sub.name)
        }
        let list = LinkParser.parseList(text)
        guard !list.servers.isEmpty else {
            throw PassageError(list.skipped > 0 ? "Passage can't use this kind of link." : "That doesn't look like a server link or a subscription address.")
        }
        let known = Set(data.servers.map(\.id))
        var seen = known
        let new = list.servers.filter { seen.insert($0.id).inserted }
        data.servers.append(contentsOf: new)
        save()
        if new.isEmpty { return "You already have \(list.servers.count == 1 ? "this server" : "these servers")." }
        return Self.summary(new.count, list.skipped, from: nil)
    }

    static func summary(_ count: Int, _ skipped: Int, from: String?) -> String {
        var s = "Added \(count) server\(count == 1 ? "" : "s")" + (from.map { " from \($0)" } ?? "") + "."
        if skipped > 0 { s += " Skipped \(skipped) that Passage can't use." }
        return s
    }

    public func importV2rayN(_ file: URL = V2rayNImport.defaultDatabase) throws -> String {
        let r = try V2rayNImport.read(file)
        var seen = Set(data.servers.map(\.id))
        let new = r.servers.filter { seen.insert($0.id).inserted }
        data.servers.append(contentsOf: new)
        let known = Set(data.subscriptions.map(\.url))
        let ids = Set(data.subscriptions.map(\.id))
        data.subscriptions.append(contentsOf: r.subscriptions.filter { !known.contains($0.url) && !ids.contains($0.id) })
        ledger.setImported(r.totals)
        save()
        saveLedger()
        guard !new.isEmpty || !r.servers.isEmpty else { return "v2rayN has no servers Passage can use." }
        return new.isEmpty ? "You already have these servers." : Self.summary(new.count, r.skipped, from: "v2rayN")
    }

    private func merge(_ servers: [Server], into id: String) {
        var seen = Set<String>()
        var new = servers.filter { seen.insert($0.id).inserted }
        for i in new.indices { new[i].subscriptionID = id }
        // Keep the one in use even if the provider dropped it, until another is chosen.
        let keep = data.servers.filter { $0.subscriptionID == id && $0.id == selected?.id && phase != .off && !seen.contains($0.id) }
        data.servers.removeAll { $0.subscriptionID == id || seen.contains($0.id) }
        data.servers.append(contentsOf: new + keep)
    }

    public func updateSubscriptions(olderThan age: TimeInterval = 0) async {
        guard !isUpdating else { return }
        let due = data.subscriptions.filter { !$0.url.isEmpty && ($0.updated.map { Date.now.timeIntervalSince($0) >= age } ?? true) }
        guard !due.isEmpty else { return }
        isUpdating = true
        defer { isUpdating = false }
        for sub in due {
            do {
                let (new, list) = try await SubscriptionClient.fetch(sub)
                guard let i = data.subscriptions.firstIndex(where: { $0.id == sub.id }) else { continue }
                var merged = new
                merged.manualLimit = data.subscriptions[i].manualLimit
                data.subscriptions[i] = merged
                if new.reportedUsed != nil { ledger.providerReported(sub.id) }
                merge(list.servers, into: sub.id)
                note("Updated \(new.name).")
            } catch {
                note(error.localizedDescription)
                if age == 0 { problem = error.localizedDescription }
            }
        }
        save()
        saveLedger()
    }

    /// Fetches newer site lists. A running core picks them up within ten minutes.
    public func updateLists(olderThan age: TimeInterval = 0) async {
        guard !isUpdatingLists, !listSources.isEmpty else { return }
        if age > 0 {
            // The files are large, so don't keep retrying when they can't be reached.
            guard Date.now.timeIntervalSince(listsUpdated ?? .distantPast) >= age, Date.now.timeIntervalSince(lastListTry) >= 6 * 3600 else { return }
        }
        // Nothing to update before there are lists, or a server to use them with.
        guard age == 0 || ((listsUpdated != nil || !data.servers.isEmpty) && FileManager.default.isExecutableFile(atPath: paths.core.path)) else { return }
        isUpdatingLists = true
        defer { isUpdatingLists = false }
        lastListTry = .now
        do {
            try paths.installCore()
            let changed = try await RuleLists.update(paths, routing: data.routing, port: phase == .on ? port : nil, sources: listSources)
            listsUpdated = RuleLists.date(paths)
            note(changed ? "Updated the site lists." : "The site lists are already up to date.")
        } catch {
            note(error.localizedDescription)
            if age == 0 { problem = error.localizedDescription }
        }
    }

    public var coreLog: [String] { core?.log ?? [] }

    private func note(_ text: String) {
        events.append(Event(text: text))
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }

    private func save() {
        do { try paths.save(data, to: paths.data) } catch { problem = "Couldn't save your servers. \(error.localizedDescription)" }
    }

    private func saveLedger() {
        lastSave = .now
        try? paths.save(ledger, to: paths.ledger)
    }
}
