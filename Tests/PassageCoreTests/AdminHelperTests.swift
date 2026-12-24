import Foundation
import Testing
@testable import PassageCore

/// A stand-in for networksetup that keeps settings in a folder and refuses changes without ADMIN=1.
struct StubTool {
    let dir = FileManager.default.temporaryDirectory.appending(path: "stub-" + UUID().uuidString)
    var tool: String { dir.appending(path: "networksetup").path }

    init(slow: Bool = false) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"""
        #!/bin/sh
        d=$(dirname "$0")
        case "$1" in
          -listallnetworkservices) printf 'note\nWi-Fi\nBob'"'"'s "LAN" $(x)\n'; exit;;
          -set*) [ "$ADMIN" = 1 ] || { echo '** Error: Command requires admin privileges.'; exit 14; }
                 [ -f "$d/slow" ] && sleep 0.0$(($$ % 6))
                 (IFS='|'; echo "$*") >> "$d/log";;
        esac
        f="$d/$2"
        case "$1" in
          -setwebproxy|-setsecurewebproxy|-setsocksfirewallproxy) k=${1#-set}; printf 'Yes %s %s' "$3" "$4" > "$f.$k";;
          -setwebproxystate|-setsecurewebproxystate|-setsocksfirewallproxystate) k=${1#-set}; k=${k%state}
            read -r on h p < "$f.$k" 2>/dev/null; [ "$3" = on ] && on=Yes || on=No; printf '%s %s %s' "$on" "$h" "$p" > "$f.$k";;
          -getwebproxy|-getsecurewebproxy|-getsocksfirewallproxy) k=${1#-get}; on=No h= p=0
            [ -f "$f.$k" ] && read -r on h p < "$f.$k"; printf 'Enabled: %s\nServer: %s\nPort: %s\n' "$on" "$h" "${p:-0}";;
          -getautoproxyurl) printf 'URL: (null)\nEnabled: No\n';;
          -getproxyautodiscovery) echo 'Auto Proxy Discovery: Off';;
          -getproxybypassdomains) echo "There aren't any bypass domains set.";;
        esac
        exit 0
        """#.write(to: URL(filePath: tool), atomically: true, encoding: .utf8)
        if slow {
            try Data().write(to: dir.appending(path: "slow"))
            let more = try String(contentsOfFile: tool, encoding: .utf8).replacingOccurrences(of: "note\\nWi-Fi", with: "note\\nPPPoE\\nUSB 10-100 LAN\\nAX\\nBridge\\nWi-Fi")
            try more.write(toFile: tool, atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
    }

    func web(_ name: String) throws -> SystemProxy.Endpoint { SystemProxy.endpoint(try AdminHelper.execute(tool, ["-getwebproxy", name]).1) }
    var log: String { (try? String(contentsOf: dir.appending(path: "log"), encoding: .utf8)) ?? "" }
}

final class Counter: @unchecked Sendable { var n = 0 }

@Suite struct AdminHelperTests {
    let odd = "Bob's \"LAN\" $(x)"

    func helper(_ stub: StubTool, _ prompts: Counter) -> AdminHelper {
        AdminHelper(tool: stub.tool) { command in
            prompts.n += 1
            let p = Process()
            p.executableURL = URL(filePath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = ["ADMIN": "1", "PATH": "/usr/bin:/bin"]
            try p.run()
            p.waitUntilExit()
        }
    }

    @Test func asksOnceForManyConnections() throws {
        let stub = try StubTool(), prompts = Counter()
        let proxy = SystemProxy(file: stub.dir.appending(path: "saved"), helper: helper(stub, prompts))
        for _ in 0..<2 {
            try proxy.enable(port: 17890)
            #expect(try stub.web("Wi-Fi") == .init(on: true, host: "127.0.0.1", port: 17890))
            #expect(try stub.web(odd).port == 17890)
            proxy.restore()
            #expect(try !stub.web("Wi-Fi").on && !stub.web(odd).on && !proxy.needsRestore)
        }
        #expect(prompts.n == 1)
    }

    @Test func putsSettingsBackWhenPassageVanishes() async throws {
        let stub = try StubTool(), prompts = Counter()
        try "Yes proxy.corp 8080".write(to: stub.dir.appending(path: "Wi-Fi.webproxy"), atomically: true, encoding: .utf8)
        try {
            let proxy = SystemProxy(file: stub.dir.appending(path: "saved"), helper: helper(stub, prompts))
            try proxy.enable(port: 17890)
            #expect(try stub.web("Wi-Fi").port == 17890)
        }()   // the helper object goes away without restoring, which closes the pipe like a crash
        for _ in 0..<100 where try stub.web(odd).on || stub.web("Wi-Fi").port != 8080 { try await Task.sleep(for: .milliseconds(30)) }
        #expect(try stub.web("Wi-Fi") == .init(on: true, host: "proxy.corp", port: 8080))
        #expect(try !stub.web(odd).on)
    }

    @Test func refusingThePasswordChangesNothing() throws {
        let stub = try StubTool()
        let proxy = SystemProxy(file: stub.dir.appending(path: "saved"), helper: AdminHelper(tool: stub.tool) { _ in throw PassageError("no") })
        #expect(throws: PassageError.self) { try proxy.enable(port: 1) }
        #expect(stub.log.isEmpty && !proxy.needsRestore)
    }

    @Test func helperOnlyRunsProxyCommands() throws {
        let stub = try StubTool(), h = helper(stub, Counter())
        _ = try h.run(["-setwebproxystate", "Wi-Fi", "off"])
        _ = try h.run(["-setdnsservers", "Wi-Fi", "6.6.6.6"])
        #expect(stub.log == "-setwebproxystate|Wi-Fi|off\n")
        #expect(throws: PassageError.self) { try h.run(["-setwebproxystate", "a\nRb", "off"]) }
    }

    /// Many changes in a row on a slow tool, as on a real Mac with eight network services.
    @Test func slowToolWithManyServices() throws {
        let stub = try StubTool(slow: true)
        let proxy = SystemProxy(file: stub.dir.appending(path: "saved"), helper: helper(stub, Counter()))
        for _ in 0..<4 {
            try proxy.enable(port: 17890)
            proxy.restore()
            for name in SystemProxy.services(try AdminHelper.execute(stub.tool, ["-listallnetworkservices"]).1) {
                #expect(try !stub.web(name).on, "\(name) was left on")
            }
        }
    }

    /// Each change must be finished when run() returns, or later checks read old settings.
    @Test func everyChangeIsFinishedOnReturn() throws {
        let stub = try StubTool(), h = helper(stub, Counter())
        var late = 0
        for round in 1...20 {
            for step in 1...6 { _ = try h.run(["-setwebproxy", "Wi-Fi", "127.0.0.1", String(round * 10 + step)]) }
            // Read the log directly: starting another program would give a late change time to land.
            if stub.log.split(separator: "\n").count != round * 6 { late += 1 }
        }
        #expect(late == 0, "\(late) of 20 rounds were late")
    }

    /// The real osascript must parse the command. Runs it without asking for administrator rights.
    @Test func quotingSurvivesAppleScript() throws {
        let nasty = "a'b\"c\\n$(x) `y`\nsecond line"
        let text = AdminHelper.appleScript("/usr/bin/printf %s " + AdminHelper.quote(nasty))
        let plain = String(text[..<text.range(of: " with prompt ")!.lowerBound])
        let (status, out) = try AdminHelper.execute("/usr/bin/osascript", ["-e", plain])
        #expect(status == 0 && out.replacingOccurrences(of: "\r", with: "\n") == nasty + "\n")
        let whole = try AdminHelper.execute("/usr/bin/osacompile", ["-o", FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".scpt").path, "-e", AdminHelper.appleScript(AdminHelper.script)])
        #expect(whole.0 == 0, "\(whole.1)")
    }
}
