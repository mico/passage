import PassageCore
import SwiftUI

struct PanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false

    var body: some View {
        Group {
            if model.data.servers.isEmpty { empty } else if choosing { servers } else { main }
        }
        .padding(18)
        .frame(width: 340)
        .onDisappear { choosing = false }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("No servers yet").font(.title2.bold())
            Text("Open Passage to paste a link or bring your servers over from v2rayN.").foregroundStyle(.secondary)
            Button { open(.servers) } label: { Text("Add servers").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.extraLarge)
            footer
        }
    }

    private var main: some View {
        let say = Explanation(model: model)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(say.word).font(.system(size: 30, weight: .bold)).foregroundStyle(model.level.color)
                    Spacer()
                    if model.phase == .on, let ms = model.quality.delay {
                        Text("\(ms) ms").font(.title3.weight(.semibold)).monospacedDigit()
                    }
                }
                Text(say.detail).font(.callout).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 6) {
                QualityChart(scores: chart).frame(height: 60)
                HStack {
                    Text("5 minutes ago")
                    Spacer()
                    if model.phase == .on { Text(failures) }
                    Spacer()
                    Text("Now")
                }
                .font(.caption).foregroundStyle(.primary.opacity(0.8))
            }
            .accessibilityElement(children: .combine)

            SwitchButton(wide: true)

            Button { choosing = true } label: {
                HStack {
                    Text(model.selected?.name ?? "").lineLimit(1)
                    Spacer()
                    Text("Change").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            .buttonStyle(.glass).controlSize(.extraLarge)

            if let server = model.selected { traffic(server) }

            ModePicker().buttonSizing(.flexible)

            Button(action: model.toggle) {
                Text(model.phase == .off ? "Connect" : model.phase == .checking ? "Cancel" : "Disconnect").frame(maxWidth: .infinity)
            }
            .modifier(MainButton(prominent: model.phase == .off))
            footer
        }
    }

    private func traffic(_ server: Server) -> some View {
        VStack(spacing: 7) {
            if let a = model.allowance(for: server) {
                HStack {
                    Text(planName(server)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text("\(formatBytes(a.left)) left of \(formatBytes(a.limit))").fontWeight(.semibold).foregroundStyle(a.isLow ? Color.fair : .primary)
                }
                AllowanceBar(allowance: a)
            } else {
                HStack {
                    Text("Used this month").foregroundStyle(.secondary)
                    Spacer()
                    Text(formatBytes(model.ledger.usage(server.id, .month).total)).fontWeight(.semibold)
                }
            }
        }
        .font(.callout).monospacedDigit()
        .padding(.horizontal, 4)
    }

    private func planName(_ server: Server) -> String {
        if model.data.limits[server.id] != nil { return "This month" }
        return model.data.subscriptions.first { $0.id == server.subscriptionID }?.name ?? "This month"
    }

    private var servers: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Servers").font(.title2.bold())
                Spacer()
                Button("Done") { choosing = false }.buttonStyle(.glass).controlSize(.large)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.data.servers) { server in
                        ServerButton(server: server) {
                            model.connect(to: server)
                            choosing = false
                        }
                    }
                }
            }
            .frame(height: min(380, CGFloat(model.data.servers.count) * 54))
            HStack {
                Button { Task { await model.testAll() } } label: { Text(model.isTesting ? "Testing" : "Test all").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                Button { Task { await model.useFastest(); choosing = false } } label: { Text("Use the fastest").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.extraLarge).disabled(model.isTesting)
        }
    }

    private var footer: some View {
        HStack {
            Button("Open Passage") { open(nil) }
            Spacer()
            Button("Settings") { open(.settings) }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.plain).font(.callout.weight(.medium)).padding(.horizontal, 4).padding(.top, 2)
    }

    private func open(_ page: Page?) {
        Navigator.shared.show(page)
        dismiss()
    }

    /// Thirty checks at ten seconds each.
    private var chart: [Int?] {
        let s: [Int?] = model.phase == .on ? model.quality.checks.suffix(30).map(\.score) : []
        return Array(repeating: nil, count: 30 - s.count) + s
    }

    private var failures: String {
        let n = model.quality.checks.suffix(30).filter { $0.ms == nil }.count
        return n == 0 ? "No failed checks" : "\(n) failed check\(n == 1 ? "" : "s")"
    }
}

/// Offers the fastest other server, only when the current one is struggling.
struct SwitchButton: View {
    @Environment(AppModel.self) private var model
    var wide = false
    var body: some View {
        if model.phase == .on, [.poor, .lost].contains(model.level), let better = model.replacement {
            Button { model.connect(to: better) } label: {
                Text("Switch to \(better.name)\(model.delay(for: better).map { ", \($0) ms" } ?? "")").lineLimit(1).frame(maxWidth: wide ? .infinity : nil)
            }
            .buttonStyle(.glassProminent).controlSize(.extraLarge)
        }
    }
}

struct MainButton: ViewModifier {
    var prominent: Bool
    func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(.glassProminent).controlSize(.extraLarge)
        } else {
            content.buttonStyle(.glass).controlSize(.extraLarge)
        }
    }
}

struct ModePicker: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Picker("What uses the server", selection: Binding(get: { model.data.routing.smart }, set: { v in model.setRouting { $0.smart = v } })) {
            Text("Smart").tag(true)
            Text("Everything").tag(false)
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.large)
        .help("Smart follows your choices in Sites. Everything sends all sites through the server.")
    }
}

struct ServerButton: View {
    @Environment(AppModel.self) private var model
    var server: Server
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        let selected = server.id == model.selected?.id
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).fontWeight(.semibold).lineLimit(1)
                    Text("\(formatBytes(model.ledger.usage(server.id, .month).total)) this month").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Pulse(level: model.level(for: server), scores: model.scores(for: server))
                Text(delayText(model, server)).monospacedDigit().frame(width: 66, alignment: .trailing)
            }
            .padding(.horizontal, 14).frame(height: 52)
            .background(selected ? .white.opacity(0.16) : hovering ? .white.opacity(0.07) : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor func delayText(_ model: AppModel, _ server: Server) -> String {
    if let ms = model.delay(for: server) { return "\(ms) ms" }
    return model.level(for: server) == .lost ? "No reply" : "Not tested"
}
