import PassageCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case connection, servers, traffic, sites, activity, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .connection: "point.topleft.down.to.point.bottomright.curvepath"
        case .servers: "server.rack"
        case .traffic: "chart.bar.xaxis"
        case .sites: "globe"
        case .activity: "list.bullet"
        case .settings: "gearshape"
        }
    }
}

/// Lets the menu bar panel open the window on a certain page.
@MainActor @Observable final class Navigator {
    static let shared = Navigator()
    var page: Page = .connection
    var adding = false
    /// Set by the menu bar item, which always exists, so the app can open its window from anywhere.
    @ObservationIgnored var openWindow: OpenWindowAction?

    func show(_ page: Page? = nil) {
        if let page { self.page = page }
        NSApp.setActivationPolicy(.regular)
        openWindow?(id: "main")
        NSApp.activate()
    }
}

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Bindable private var nav = Navigator.shared

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { nav.page }, set: { nav.page = $0 ?? nav.page })) { page in
                Label(page.title, systemImage: page.icon).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) { if !model.data.servers.isEmpty { status } }
        } detail: {
            Group {
                if model.data.servers.isEmpty, nav.page != .settings, nav.page != .activity { Welcome() } else {
                    switch nav.page {
                    case .connection: ConnectionPage()
                    case .servers: ServersPage()
                    case .traffic: TrafficPage()
                    case .sites: SitesPage()
                    case .activity: ActivityPage()
                    case .settings: SettingsPage()
                    }
                }
            }
            .frame(minWidth: 640, minHeight: 520)
        }
        .sheet(isPresented: $nav.adding) { AddSheet() }
        .alert("Something went wrong", isPresented: Binding(get: { model.problem != nil && model.phase != .checking }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            Pulse(level: model.level, scores: model.quality.checks.suffix(6).map(\.score), scale: 1.5)
            Text(model.phase == .checking ? "Checking" : model.phase == .off ? "Not connected"
                 : model.level.word + (model.quality.delay.map { ", \($0) ms" } ?? "")).fontWeight(.semibold)
            if let s = model.selected, let a = model.allowance(for: s) {
                Text("\(formatBytes(a.left)) left").font(.callout).foregroundStyle(a.isLow ? Color.fair : .secondary)
            }
            Button(action: model.toggle) {
                Text(model.phase == .off ? "Connect" : model.phase == .checking ? "Cancel" : "Disconnect").frame(maxWidth: .infinity)
            }
            .modifier(MainButton(prominent: model.phase == .off))
        }
        .padding(14)
    }
}

struct Welcome: View {
    @Environment(AppModel.self) private var model
    @State private var message: String?

    var body: some View {
        VStack(spacing: 18) {
            Pulse(level: .good, scores: [5, 7, 9, 8, 10, 9], scale: 4)
            Text("Add your servers").font(.largeTitle.bold())
            Text(V2rayNImport.isAvailable ? "Passage can copy your servers from v2rayN. Nothing in v2rayN changes."
                 : "Paste a server link or a subscription address from your provider.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if V2rayNImport.isAvailable {
                    Button("Copy from v2rayN") { importNow() }.buttonStyle(.glassProminent)
                    Button("Paste a link") { Navigator.shared.adding = true }.buttonStyle(.glass)
                } else {
                    Button("Paste a link") { Navigator.shared.adding = true }.buttonStyle(.glassProminent)
                }
            }
            .controlSize(.extraLarge)
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func importNow() {
        do {
            message = try model.importV2rayN()
            Navigator.shared.page = .servers
            Task { await model.updateSubscriptions(olderThan: 60); await model.testAll() }
        } catch { message = error.localizedDescription }
    }
}

struct PageTitle<Trailing: View>: View {
    var title: String, subtitle: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 30, weight: .bold)).lineLimit(2)
                Text(subtitle).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing.fixedSize()
        }
    }
}

// MARK: - Connection

struct ConnectionPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                PageTitle(title: title, subtitle: Explanation(model: model).detail) { ModePicker() }
                SwitchButton()
                RouteMap().frame(height: 250)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quality over the last hour").font(.title3.weight(.semibold))
                    TimelineView(.periodic(from: .now, by: 10)) { t in
                        QualityChart(scores: model.phase == .on ? model.quality.minutes(now: t.date) : Array(repeating: nil, count: 60), spacing: 4)
                    }
                    .frame(height: 110)
                    HStack {
                        Text("1 hour ago"); Spacer()
                        if model.phase == .on { Text(model.quality.failures(since: .distantPast) == 0 ? "No failed checks" : "\(model.quality.failures(since: .distantPast)) failed checks") }
                        Spacer(); Text("Now")
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(36)
        }
    }

    private var title: String {
        // The map below names the server, so long names don't crowd the heading.
        switch (model.phase, model.level) {
        case (.off, _): "Not connected"
        case (.checking, _): "Checking"
        case (.on, .lost): "The server isn't answering"
        case (.on, let level): "\(level.word) connection"
        }
    }
}

/// Blue is the way through the server, orange goes straight out.
struct RouteMap: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let on = model.phase == .on && model.level != .lost, routing = model.data.routing
        GeometryReader { geo in
            let w = geo.size.width, left: CGFloat = 20, right = w - 20, top: CGFloat = 88, low: CGFloat = 200
            ZStack(alignment: .topLeading) {
                Path { p in p.move(to: CGPoint(x: left, y: top)); p.addLine(to: CGPoint(x: right, y: top)) }
                    .stroke(on || model.phase == .checking ? Color.routeBlue : .gray, style: StrokeStyle(lineWidth: 10, lineCap: .round, dash: on ? [] : [0.1, 20]))
                Path { p in
                    p.move(to: CGPoint(x: left, y: top))
                    p.addLine(to: CGPoint(x: left, y: low - 48))
                    p.addQuadCurve(to: CGPoint(x: left + 48, y: low), control: CGPoint(x: left, y: low))
                    p.addLine(to: CGPoint(x: right, y: low))
                }
                .stroke(Color.routeOrange, style: StrokeStyle(lineWidth: 10))
                stop(true).position(x: left, y: top)
                stop(on).position(x: w / 2, y: top)
                stop(on).position(x: right, y: top)
                stop(true).position(x: right, y: low)
                Text("Your Mac").font(.title3.weight(.semibold)).offset(x: 2, y: 38)
                VStack(spacing: 2) {
                    Text(model.selected?.name ?? "").font(.title2.bold()).lineLimit(1).frame(maxWidth: w * 0.45)
                    Text(model.selected.map { delayText(model, $0) } ?? "").foregroundStyle(.secondary).monospacedDigit()
                }
                .position(x: w / 2, y: 36)
                Text("Internet").font(.title3.weight(.semibold)).frame(width: w - 4, alignment: .trailing).offset(y: 38)
                if on {
                    Text("Down \(rate(model.speed.down)), up \(rate(model.speed.up))").foregroundStyle(Color.chartBlue).fontWeight(.semibold).monospacedDigit().offset(x: 78, y: 104)
                    Text("Direct \(rate(model.directSpeed.total))").foregroundStyle(Color.routeOrange).fontWeight(.semibold).monospacedDigit().offset(x: 78, y: 168)
                }
                Text(model.phase == .off ? "All sites" : routing.smart ? "Direct sites" : "Home network").font(.title3.weight(.semibold))
                    .frame(width: w - 4, alignment: .trailing).offset(y: 222)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stop(_ active: Bool) -> some View {
        Circle().fill(Color(nsColor: .windowBackgroundColor)).stroke(active ? .white : .gray, lineWidth: 7).frame(width: 27, height: 27)
    }
}

// MARK: - Servers

struct ServersPage: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var renaming: Server?
    @State private var limiting: Server?
    @State private var removing: Server?
    @State private var newName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageTitle(title: "Servers", subtitle: "Click a server to use it. Taller bars are better.") {
                    HStack {
                        Button(model.isTesting ? "Testing" : "Test all") { Task { await model.testAll() } }.disabled(model.isTesting)
                        Button("Add") { Navigator.shared.adding = true }
                    }
                    .buttonStyle(.glass).controlSize(.extraLarge)
                }
                ForEach(groups, id: \.name) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(group.name).font(.headline)
                            Spacer()
                            Text("Used this month").font(.callout).foregroundStyle(.secondary).padding(.trailing, 18)
                        }
                        .padding(.leading, 18)
                        ForEach(group.servers) { server in
                            ServerRow(server: server) { model.connect(to: server) }
                                .contextMenu {
                                    Button("Use this server") { model.connect(to: server) }
                                    Divider()
                                    Button("Rename") { newName = server.name; renaming = server }
                                    Button("Set monthly limit") { limiting = server }
                                    Divider()
                                    Button("Remove", role: .destructive) { removing = server }
                                }
                        }
                    }
                }
                if groups.isEmpty { Text("No server matches that search.").foregroundStyle(.secondary) }
            }
            .padding(36)
        }
        .searchable(text: $search, prompt: "Search servers")
        .alert("Rename server", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let s = renaming { model.rename(s.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let s = removing { model.remove(server: s.id) } }
        } message: { Text("You'll need its link to add it again.") }
        .sheet(item: $limiting) { s in
            LimitSheet(name: s.name, current: model.data.limits[s.id]) { model.setLimit($0, server: s.id) }
        }
    }

    private var groups: [(name: String, servers: [Server])] {
        func match(_ list: [Server]) -> [Server] { search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        let own = model.data.servers.filter { s in !model.data.subscriptions.contains { $0.id == s.subscriptionID } }
        return (model.data.subscriptions.map { ($0.name, match(model.servers(in: $0.id))) } + [("Added by you", match(own))]).filter { !$0.1.isEmpty }
    }
}

struct ServerRow: View {
    @Environment(AppModel.self) private var model
    var server: Server
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        let selected = server.id == model.selected?.id
        Button(action: action) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(server.kind.title).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Pulse(level: model.level(for: server), scores: model.scores(for: server), scale: 1.4)
                Text(delayText(model, server)).frame(width: 84, alignment: .trailing)
                Text(formatBytes(model.ledger.usage(server.id, .month).total)).frame(width: 84, alignment: .trailing)
            }
            .monospacedDigit().padding(.horizontal, 18).frame(height: 60)
            .background(selected ? .white.opacity(0.14) : hovering ? .white.opacity(0.06) : .clear, in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LimitSheet: View {
    var name: String
    var current: Int64?
    var save: (Int64?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Monthly limit for \(name)").font(.title2.bold())
            Text("Passage counts what this Mac uses from the first of each month. Other devices aren't included.").foregroundStyle(.secondary)
            HStack {
                TextField("Limit", text: $text, prompt: Text("100")).textFieldStyle(.roundedBorder).frame(width: 120).onSubmit(done)
                Text("GB")
            }
            HStack {
                if current != nil { Button("Remove limit") { save(nil); dismiss() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: done).keyboardShortcut(.defaultAction).disabled(bytes == nil)
            }
        }
        .controlSize(.large).padding(24).frame(width: 420)
        .onAppear { if let current { text = (Double(current) / 1e9).formatted(.number.grouping(.never)) } }
    }

    private var bytes: Int64? {
        let n = Double(text.replacingOccurrences(of: ",", with: "."))
        return n.flatMap { $0 > 0 && $0 < 1e6 ? Int64($0 * 1e9) : nil }
    }
    private func done() { if let bytes { save(bytes); dismiss() } }
}

struct AddSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var message = ""
    @State private var failed = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add servers").font(.title2.bold())
            Text("Paste one or more server links, or a subscription address.").foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body.monospaced()).scrollContentBackground(.hidden).padding(8)
                .background(.white.opacity(0.07), in: .rect(cornerRadius: 12)).frame(height: 120)
                .accessibilityLabel("Links")
            if !message.isEmpty { Text(message).foregroundStyle(failed ? Color.lost : .primary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if V2rayNImport.isAvailable { Button("Copy from v2rayN", action: importNow) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(working ? "Adding" : "Add", action: add).keyboardShortcut(.defaultAction)
                    .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .controlSize(.large).padding(24).frame(width: 520)
        .onAppear {
            // Only looks at the clipboard when it already holds something Passage understands.
            if let clip = NSPasteboard.general.string(forType: .string), !LinkParser.parseList(clip).servers.isEmpty { text = clip }
        }
    }

    private func add() {
        working = true
        Task {
            do {
                message = try await model.add(text)
                failed = false
                text = ""
                Task { await model.testAll() }
            } catch {
                message = error.localizedDescription
                failed = true
            }
            working = false
        }
    }

    private func importNow() {
        do {
            message = try model.importV2rayN()
            failed = false
            Task { await model.updateSubscriptions(olderThan: 60); await model.testAll() }
        } catch {
            message = error.localizedDescription
            failed = true
        }
    }
}
