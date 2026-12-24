import CryptoKit
import Foundation

/// The lists that tell Smart which addresses belong to which service or country.
/// They come from Loyalsoldier/v2ray-rules-dat, which is rebuilt every day.
public enum RuleLists {
    static let files = ["geosite.dat", "geoip.dat"]

    /// Tried in order. The first compresses its downloads, and is often reachable where GitHub isn't.
    public static let sources = [
        URL(string: "https://cdn.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/")!,
        URL(string: "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/")!,
    ]

    /// When the older of the two files was last known to be current.
    public static func date(_ paths: Paths) -> Date? {
        let dates = files.compactMap {
            (try? FileManager.default.attributesOfItem(atPath: paths.bin.appending(path: $0).path))?[.modificationDate] as? Date
        }
        return dates.count == files.count ? dates.min() : nil
    }

    /// Replaces the lists only after the core has accepted the new ones. Returns whether anything changed.
    /// Goes through the server when given its local port.
    public static func update(_ paths: Paths, routing: Routing, port: Int?, sources: [URL] = sources) async throws -> Bool {
        let c = URLSessionConfiguration.ephemeral
        if let port { c.connectionProxyDictionary = Probe.proxy(port) }
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 300
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }

        let fm = FileManager.default
        defer { try? fm.removeItem(at: paths.newLists) }
        do {
            try paths.prepare()
            try? fm.removeItem(at: paths.newLists)
            try fm.createDirectory(at: paths.newLists, withIntermediateDirectories: true)
            var changed: [String] = []
            for name in files where try await fetch(name, from: sources, paths, session) { changed.append(name) }
            if !changed.isEmpty {
                try await Task.detached { try check(paths, routing) }.value
                try install(changed, paths)
            }
            for name in files {
                try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: paths.bin.appending(path: name).path)
            }
            return !changed.isEmpty
        } catch {
            throw PassageError("Couldn't update the site lists. Smart keeps using the ones it has. \(error.localizedDescription)")
        }
    }

    /// The file and its checksum are cached apart on some mirrors, so one may be a day older for a few hours.
    /// Only that file then comes from the next source.
    private static func fetch(_ name: String, from sources: [URL], _ paths: Paths, _ session: URLSession) async throws -> Bool {
        var last: Error = PassageError("There is nowhere to get them from.")
        for source in sources {
            do { return try await fetch(name, from: source, paths, session) } catch { last = error }
        }
        throw last
    }

    /// Puts one current list in the waiting folder. Returns false when it is the one already in use.
    private static func fetch(_ name: String, from source: URL, _ paths: Paths, _ session: URLSession) async throws -> Bool {
        let (text, reply) = try await session.data(from: source.appending(path: name + ".sha256sum"))
        let sum = String(decoding: text, as: UTF8.self).prefix { !$0.isWhitespace }.lowercased()
        guard (reply as? HTTPURLResponse)?.statusCode == 200, sum.count == 64, sum.allSatisfy(\.isHexDigit) else {
            throw PassageError("\(source.host() ?? "The source") didn't answer as expected.")
        }
        let current = paths.bin.appending(path: name), new = paths.newLists.appending(path: name)
        if (try? digest(current)) == sum {
            // The check below needs both files side by side.
            try FileManager.default.copyItem(at: current, to: new)
            return false
        }
        let (file, answer) = try await session.download(from: source.appending(path: name))
        defer { try? FileManager.default.removeItem(at: file) }
        guard (answer as? HTTPURLResponse)?.statusCode == 200, try digest(file) == sum else {
            throw PassageError("The download didn't match its checksum.")
        }
        try FileManager.default.moveItem(at: file, to: new)
        return true
    }

    static func digest(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    /// Has the core load the new lists with the rules in use, without opening any connection.
    private static func check(_ paths: Paths, _ routing: Routing) throws {
        let old = paths.ruleData(region: routing.region), new = paths.ruleData(region: routing.region, in: paths.newLists)
        // A running core still refers to every list it started with.
        guard old.sites.isSubset(of: new.sites), old.ips.isSubset(of: new.ips) else { throw PassageError("The new lists lack some that are in use.") }
        var smart = routing
        smart.smart = true
        let nobody = Server(kind: .trojan, name: "", address: "127.0.0.1", port: 1, secret: "x")
        let config = XrayConfig.main(server: nobody, routing: smart, rules: new, port: 1, metricsPort: 2)
        guard try Core.accepts(config, core: paths.core, lists: paths.newLists) else { throw PassageError("Xray can't read the new lists.") }
    }

    /// Swaps the files in, or puts every old one back.
    private static func install(_ names: [String], _ paths: Paths) throws {
        let fm = FileManager.default
        var undo: [(old: URL, place: URL)] = []
        do {
            for name in names {
                let place = paths.bin.appending(path: name), old = paths.newLists.appending(path: name + ".old")
                if fm.fileExists(atPath: place.path) {
                    try fm.copyItem(at: place, to: old)
                    undo.append((old, place))
                }
                // rename() replaces in one step, so the core never sees half a file.
                guard rename(paths.newLists.appending(path: name).path, place.path) == 0 else {
                    throw PassageError(String(cString: strerror(errno)))
                }
            }
        } catch {
            for u in undo { _ = rename(u.old.path, u.place.path) }
            throw error
        }
    }
}
