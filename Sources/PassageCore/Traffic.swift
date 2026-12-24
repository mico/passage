import Foundation

public struct Usage: Codable, Hashable, Sendable {
    public var up: Int64 = 0
    public var down: Int64 = 0
    public var total: Int64 { up + down }
    public init(up: Int64 = 0, down: Int64 = 0) {
        self.up = up
        self.down = down
    }
    public static func += (a: inout Usage, b: Usage) {
        a.up += b.up
        a.down += b.down
    }
}

public enum Period: String, CaseIterable, Sendable {
    case today, month, all
}

/// One service's bytes on each line.
public struct ServiceUse: Identifiable, Equatable, Sendable {
    /// Empty for traffic that belongs to no known service.
    public let id: String
    public var server = Usage()
    public var direct = Usage()
    public var total: Int64 { server.total + direct.total }
    public var name: String { Service.title(id) }
    public init(id: String) { self.id = id }
}

/// Bytes per server per day, counted on this Mac.
public struct Ledger: Codable, Sendable {
    /// server id -> "2026-12-23" -> usage
    public private(set) var days: [String: [String: Usage]] = [:]
    /// Totals brought over from v2rayN. They have no dates, so they only count in "all time".
    public private(set) var imported: [String: Usage] = [:]

    /// Bytes counted since each provider last reported, by subscription id.
    public private(set) var sinceReport: [String: Int64] = [:]

    /// "proxy:youtube" or "direct:apple" -> day -> usage. Older days are kept as whole months, like "2026-11".
    /// Holds services only, never single sites.
    private var services: [String: [String: Usage]] = [:]
    public private(set) var servicesSince: Date?

    public init() {}

    /// Files saved by earlier versions lack the newer fields, and must still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = try c.decodeIfPresent([String: [String: Usage]].self, forKey: .days) ?? [:]
        imported = try c.decodeIfPresent([String: Usage].self, forKey: .imported) ?? [:]
        sinceReport = try c.decodeIfPresent([String: Int64].self, forKey: .sinceReport) ?? [:]
        services = try c.decodeIfPresent([String: [String: Usage]].self, forKey: .services) ?? [:]
        servicesSince = try c.decodeIfPresent(Date.self, forKey: .servicesSince)
    }

    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: calendar.timeZone, from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public mutating func add(_ use: Usage, server: String, subscription: String? = nil, on date: Date = .now) {
        guard use.total > 0 else { return }
        if let subscription { sinceReport[subscription, default: 0] += use.total }
        days[server, default: [:]][Self.day(date), default: Usage()] += use
    }

    /// Adds bytes the core counted for one of its outbounds.
    public mutating func add(_ use: Usage, tag: String, on date: Date = .now) {
        guard use.total > 0 else { return }
        if servicesSince == nil { servicesSince = date }
        let today = Self.day(date)
        var days = services[tag] ?? [:]
        if days[today] == nil {
            for (day, old) in days where day.count > 7 && day.prefix(7) != today.prefix(7) {
                days[day] = nil
                days[String(day.prefix(7)), default: Usage()] += old
            }
        }
        days[today, default: Usage()] += use
        services[tag] = days
    }

    /// What each service used on each line, the largest first and the unnamed rest last.
    public func services(_ period: Period, now: Date = .now) -> [ServiceUse] {
        var out: [String: ServiceUse] = [:]
        for (tag, days) in services {
            let sum = Self.sum(days, period, now)
            guard sum.total > 0 else { continue }
            let (viaServer, id) = Self.split(tag)
            if viaServer { out[id, default: ServiceUse(id: id)].server += sum } else { out[id, default: ServiceUse(id: id)].direct += sum }
        }
        return out.values.sorted { a, b in
            if a.id.isEmpty != b.id.isEmpty { return b.id.isEmpty }
            return a.total == b.total ? a.id < b.id : a.total > b.total
        }
    }

    static func split(_ tag: String) -> (viaServer: Bool, id: String) {
        let parts = tag.split(separator: ":", maxSplits: 1)
        return (parts.first == "proxy", parts.count == 2 ? String(parts[1]) : "")
    }

    private static func sum(_ days: [String: Usage], _ period: Period, _ now: Date) -> Usage {
        let today = day(now)
        var sum = Usage()
        for (day, use) in days {
            switch period {
            case .today: if day == today { sum += use }
            case .month: if day.prefix(7) == today.prefix(7) { sum += use }
            case .all: sum += use
            }
        }
        return sum
    }

    public mutating func setImported(_ totals: [String: Usage]) {
        // Replaces rather than adds, so importing twice doesn't count twice.
        for (id, use) in totals { imported[id] = use }
    }

    public mutating func providerReported(_ subscription: String) { sinceReport[subscription] = 0 }

    public func usage(_ server: String, _ period: Period, now: Date = .now) -> Usage {
        var sum = Self.sum(days[server] ?? [:], period, now)
        if period == .all, let old = imported[server] { sum += old }
        return sum
    }
}

/// Turns the core's running totals into differences, coping with a restart.
public struct CounterDelta: Sendable {
    private var last = Usage()
    public init() {}
    public mutating func update(_ now: Usage) -> Usage {
        let reset = now.up < last.up || now.down < last.down
        let delta = reset ? now : Usage(up: now.up - last.up, down: now.down - last.down)
        last = now
        return delta
    }
}

public struct Allowance: Equatable, Sendable {
    public var limit: Int64
    public var used: Int64
    /// The provider's own figure, which covers every device.
    public var fromProvider: Bool
    public var left: Int64 { max(0, limit - used) }
    public var fraction: Double { limit > 0 ? min(1, Double(used) / Double(limit)) : 0 }
    public var isLow: Bool { limit > 0 && Double(left) < Double(limit) * 0.1 }
}

public func formatBytes(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(max(0, bytes)), unit = 0
    while value >= 999.5, unit < units.count - 1 { value /= 1000; unit += 1 }
    value = value >= 100 || unit < 2 ? value.rounded() : (value * 10).rounded() / 10
    let digits = value == value.rounded() ? 0 : 1
    return String(format: "%.\(digits)f %@", value, units[unit])
}
