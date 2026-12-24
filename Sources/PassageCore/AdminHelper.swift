import Foundation

/// Runs `networksetup`, asking for an administrator password only when macOS insists on one.
///
/// Some Macs require a password for every system-wide change. Rather than asking on each connect,
/// one prompt starts a small root helper that lives as long as Passage does. The helper:
/// - runs nothing but `networksetup`, and only its proxy commands
/// - takes orders over a pipe that only Passage holds, and never writes to a file
/// - puts the earlier settings back by itself if Passage disappears
public final class AdminHelper: @unchecked Sendable {
    /// Starts a shell command as root. Replaced in tests.
    public typealias Launcher = @Sendable (_ command: String) throws -> Void

    private let lock = NSLock()
    private let tool: String
    private let launch: Launcher
    private var pipe: Int32 = -1
    private var folder: URL?
    private var undo: (port: Int, commands: [[String]]) = (0, [])

    public init(tool: String = "/usr/sbin/networksetup", launch: @escaping Launcher = AdminHelper.askForPassword) {
        self.tool = tool
        self.launch = launch
    }

    deinit { close() }

    static let script = #"""
    trap '' HUP
    exec 3<"$1" || exit 1
    ns=$2 tab=$(printf '\t') undo= port=
    set -f
    run() {
      IFS=$tab; set -- $1; unset IFS
      case "$1" in
        -setwebproxy|-setsecurewebproxy|-setsocksfirewallproxy|-setwebproxystate|-setsecurewebproxystate|-setsocksfirewallproxystate|-setproxybypassdomains|-setautoproxyurl|-setautoproxystate|-setproxyautodiscovery)
          "$ns" "$@" </dev/null 3<&- ;;
      esac
    }
    while IFS= read -r line <&3; do
      body=${line#?}
      case "$line" in
        R*) run "$body" ;;
        U*) undo="$undo$body
    " ;;
        C*) undo= ;;
        P*) port=$body ;;
      esac
    done
    last= mine=
    printf '%s' "$undo" | while IFS= read -r line; do
      rest=${line#*"$tab"}; name=${rest%%"$tab"*}
      if [ "$name" != "$last" ]; then
        last=$name mine=
        "$ns" -getwebproxy "$name" </dev/null | grep -q "^Port: $port\$" && mine=1
      fi
      [ -n "$mine" ] && run "$line"
    done
    """#

    /// What the helper should run if Passage vanishes. Empty once settings are back to normal.
    public func setUndo(port: Int, _ commands: [[String]]) {
        lock.withLock {
            undo = (port, commands)
            if pipe >= 0 { sendUndo() }
        }
    }

    public func run(_ args: [String]) throws -> String {
        try lock.withLock {
            let changes = args.first?.hasPrefix("-set") == true
            if changes, pipe >= 0 { try send(args); return "" }
            let (status, text) = try Self.execute(tool, args)
            if status == 0, !text.contains("requires admin privileges") { return text }
            guard changes, text.contains("admin privileges") else {
                throw PassageError("macOS didn't allow the proxy change. \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            try start()
            try send(args)
            return ""
        }
    }

    static func execute(_ tool: String, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: tool)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, text)
    }

    // MARK: Helper

    private func start() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "passage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let orders = dir.appending(path: "orders").path
        // Opened for reading too, so opening doesn't wait for the helper. Closed for child programs,
        // or a leftover core could keep the helper alive after a crash.
        guard mkfifo(orders, 0o600) == 0 else { throw PassageError("Couldn't prepare the proxy change.") }
        let fd = open(orders, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw PassageError("Couldn't prepare the proxy change.") }
        folder = dir
        pipe = fd
        do {
            try launch((["/bin/sh", "-c", Self.script, "passage-proxy", orders, tool].map(Self.quote)).joined(separator: " ") + " >/dev/null 2>&1 &")
            try wait()
        } catch {
            close()
            throw error
        }
        // Connected now, so nothing else can find the pipe.
        try? FileManager.default.removeItem(at: dir)
        sendUndo()
    }

    private func close() {
        if pipe >= 0 { Darwin.close(pipe) }
        pipe = -1
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    private func sendUndo() {
        write("C")
        write("P\(undo.port)")
        for c in undo.commands { write("U" + c.joined(separator: "\t")) }
    }

    private func send(_ args: [String]) throws {
        guard !args.contains(where: { $0.contains("\t") || $0.contains("\n") }) else { throw PassageError("A network name can't be used.") }
        write("R" + args.joined(separator: "\t"))
        do { try wait() } catch { close(); throw error }
    }

    private func write(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        var done = 0
        while done < bytes.count {
            let n = bytes[done...].withUnsafeBytes { Darwin.write(pipe, $0.baseAddress, $0.count) }
            if n <= 0 { if errno == EINTR { continue }; return }
            done += n
        }
    }

    /// Returns once the helper has finished everything sent so far. It reads one line at a time and
    /// finishes each before the next, so when this empty order has left the pipe, all earlier ones are done.
    private func wait() throws {
        write("N")
        let end = Date.now.addingTimeInterval(15)
        while Date.now < end {
            // Passage can read the pipe too, so "nothing to read" means the helper took it all.
            var check = pollfd(fd: pipe, events: Int16(POLLIN), revents: 0)
            if poll(&check, 1, 0) == 0 { return }
            usleep(2000)
        }
        throw PassageError("The proxy change stopped responding. Try again.")
    }

    // MARK: Password prompt

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func appleScript(_ command: String) -> String {
        let text = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(text)\" with prompt \"Passage needs to change this Mac's proxy settings. It asks once each time you open it.\" with administrator privileges"
    }

    public static let askForPassword: Launcher = { command in
        let (status, text) = try execute("/usr/bin/osascript", ["-e", appleScript(command)])
        guard status != 0 else { return }
        if text.contains("-128") { throw PassageError("Passage needs an administrator password to connect on this Mac. Nothing was changed.") }
        throw PassageError("macOS didn't allow the proxy change. \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}
