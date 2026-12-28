import Foundation
import Testing
@testable import PassageCore

/// Uses stand-in files, so these run without a real core.
@Suite struct BundledCoreTests {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appending(path: "passage-bundle-" + UUID().uuidString)

    private func folder(_ name: String, _ text: String) throws -> URL {
        let bin = root.appending(path: name)
        try fm.createDirectory(at: bin.appending(path: "xray"), withIntermediateDirectories: true)
        for file in RuleLists.files + ["xray/xray"] { try Data(text.utf8).write(to: bin.appending(path: file)) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "xray/xray").path)
        return bin
    }

    private func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    @Test func appCoreRunsInPlaceAndListsAreCopied() throws {
        defer { try? fm.removeItem(at: root) }
        let app = try folder("app", "app"), other = try folder("v2rayN", "other")
        let paths = Paths(home: root.appending(path: "home"), bundled: app)
        try paths.installCore(from: [other])
        #expect(paths.core == app.appending(path: "xray/xray"))
        #expect(!fm.fileExists(atPath: paths.copiedCore.path))
        for name in RuleLists.files { #expect(text(paths.bin.appending(path: name)) == "app") }
    }

    @Test func updatedListsAndAnOlderCopiedCoreDontGetInTheWay() throws {
        defer { try? fm.removeItem(at: root) }
        let home = root.appending(path: "home")
        // As left by a version of Passage that copied its core from v2rayN.
        try Paths(home: home).installCore(from: [try folder("v2rayN", "old")])
        let paths = Paths(home: home, bundled: try folder("app", "app"))
        try Data("newer".utf8).write(to: paths.bin.appending(path: "geosite.dat"))
        try fm.removeItem(at: paths.bin.appending(path: "geoip.dat"))
        try paths.installCore(from: [])
        #expect(text(paths.core) == "app")
        #expect(text(paths.bin.appending(path: "geosite.dat")) == "newer")
        #expect(text(paths.bin.appending(path: "geoip.dat")) == "app")
    }

    @Test func withoutAnAppCoreItStillComesFromV2rayN() throws {
        defer { try? fm.removeItem(at: root) }
        let paths = Paths(home: root.appending(path: "home"))
        #expect(throws: PassageError.self) { try paths.installCore(from: []) }
        try paths.installCore(from: [try folder("v2rayN", "other")])
        #expect(text(paths.core) == "other")
    }
}
