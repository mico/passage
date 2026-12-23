import Foundation

public enum Level: String, Sendable, CaseIterable {
    case good, fair, poor, lost, off

    public var word: String {
        switch self {
        case .good: "Good"
        case .fair: "Fair"
        case .poor: "Poor"
        case .lost: "No reply"
        case .off: "Off"
        }
    }
}

public struct Check: Sendable, Hashable {
    public var date: Date
    /// Nil when the request failed.
    public var ms: Int?
    public init(date: Date = .now, ms: Int?) {
        self.date = date
        self.ms = ms
    }

    /// Bar height, 1 to 10. Zero is a failed check.
    public var score: Int { Self.score(ms) }

    public static func score(_ ms: Int?) -> Int {
        guard let ms else { return 0 }
        let limits = [60, 120, 200, 260, 340, 450, 600, 900, 1500]
        return 10 - (limits.firstIndex { ms <= $0 } ?? 9)
    }
}

public struct Quality: Sendable {
    /// Newest last. One hour at one check every ten seconds.
    public private(set) var checks: [Check] = []
    public init() {}

    public mutating func add(_ check: Check) {
        checks.append(check)
        checks.removeAll { $0.date < check.date.addingTimeInterval(-3600) }
    }

    public mutating func clear() { checks = [] }

    /// Judged on the last six checks, so one slow page doesn't change the icon.
    public var level: Level {
        let recent = checks.suffix(6)
        guard !recent.isEmpty else { return .off }
        if recent.suffix(2).allSatisfy({ $0.ms == nil }) { return .lost }
        let good = recent.compactMap(\.ms).sorted()
        let failed = recent.count - good.count
        let median = good[good.count / 2]
        if failed >= 2 || median > 450 { return .poor }
        if failed == 1 || median > 200 { return .fair }
        return .good
    }

    /// Typical delay over the last few successful checks.
    public var delay: Int? {
        let good = checks.suffix(6).compactMap(\.ms).sorted()
        return good.isEmpty ? nil : good[good.count / 2]
    }

    /// One bar per minute for the last hour. Nil where nothing was measured.
    public func minutes(now: Date = .now) -> [Int?] {
        (0..<60).map { i in
            let end = now.addingTimeInterval(-60 * Double(59 - i)), start = end.addingTimeInterval(-60)
            let scores = checks.filter { $0.date > start && $0.date <= end }.map(\.score)
            guard !scores.isEmpty else { return nil }
            // A failure inside the minute should show, not be averaged away.
            return scores.contains(0) ? min(4, scores.reduce(0, +) / scores.count) : scores.reduce(0, +) / scores.count
        }
    }

    public func failures(since date: Date) -> Int { checks.filter { $0.date >= date && $0.ms == nil }.count }
}

/// Times one small request, either through a local proxy port or straight out.
public final class Probe: @unchecked Sendable {
    private let session: URLSession
    private let url: URL

    public static let page = URL(string: "https://www.gstatic.com/generate_204")!
    /// Apple's own connectivity page, reachable almost everywhere.
    public static let direct = URL(string: "http://captive.apple.com/hotspot-detect.html")!

    public init(port: Int?, url: URL = Probe.page, timeout: TimeInterval = 6) {
        self.url = url
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.connectionProxyDictionary = port.map { Self.proxy($0) } ?? [:]
        session = URLSession(configuration: c)
    }

    deinit { session.invalidateAndCancel() }

    static func proxy(_ port: Int) -> [AnyHashable: Any] {
        ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port,
         "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port]
    }

    private final class Timer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        var ms: Int?
        func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) {
            // Request sent to first byte back: the round trip, without connection setup.
            if let t = m.transactionMetrics.last, let a = t.requestStartDate, let b = t.responseStartDate {
                ms = max(1, Int(b.timeIntervalSince(a) * 1000))
            }
        }
    }

    public func measure() async -> Int? {
        let timer = Timer(), start = Date.now
        guard let (_, response) = try? await session.data(from: url, delegate: timer),
              let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
        return timer.ms ?? max(1, Int(Date.now.timeIntervalSince(start) * 1000))
    }
}
