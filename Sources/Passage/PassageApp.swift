import AppKit
import PassageCore
import SwiftUI

@main
struct PassageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppDelegate.model

    var body: some Scene {
        MenuBarExtra {
            PanelView().environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Passage", id: "main") {
            MainWindow().environment(model)
        }
        .defaultSize(width: 1040, height: 700)
        // With no servers yet, the window is where to start.
        .defaultLaunchBehavior(AppDelegate.model.data.servers.isEmpty ? .presented : .suppressed)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let model = AppModel()
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        Self.model.start()
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
        // A first launch has no Dock icon to bring its window forward, so do it here.
        if Self.model.data.servers.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Navigator.shared.show() }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { n in
            let id = (n.object as? NSWindow)?.identifier?.rawValue ?? ""
            MainActor.assumeIsolated { if id.hasPrefix("main") { NSApp.setActivationPolicy(.regular) } }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { n in
            let id = (n.object as? NSWindow)?.identifier?.rawValue ?? ""
            // Back to living only in the menu bar.
            MainActor.assumeIsolated { if id.hasPrefix("main") { NSApp.setActivationPolicy(.accessory) } }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    /// Opening Passage again from Finder or Spotlight shows its window.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Navigator.shared.show()
        return false
    }

    func applicationWillTerminate(_ note: Notification) { Self.model.shutdown() }
}

struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let server = model.selected
        let low = server.flatMap(model.allowance).flatMap { $0.isLow ? formatBytes($0.left) : nil }
        Image(nsImage: PulseIcon.menuBar(level: model.level, scores: model.quality.checks.suffix(6).map(\.score), note: low))
            .onAppear { Navigator.shared.openWindow = openWindow }
            .accessibilityLabel("Passage, " + (model.phase == .checking ? "checking" : model.level.word) + (low.map { ", \($0) left" } ?? ""))
    }
}
