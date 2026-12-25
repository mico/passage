import PassageCore
import ServiceManagement
import SwiftUI

// MARK: - Traffic

struct TrafficPage: View {
    @Environment(AppModel.self) private var model
    @State private var period = Period.month
    @State private var limiting: Target?

    enum Target: Identifiable {
        case server(Server), subscription(Subscription)
        var id: String { switch self { case .server(let s): s.id; case .subscription(let s): s.id } }
        var name: String { switch self { case .server(let s): s.name; case .subscription(let s): s.name } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                PageTitle(title: "Traffic", subtitle: subtitle) {
                    Picker("Period", selection: $period) {
                        Text("Today").tag(Period.today)
                        Text("Month").tag(Period.month)
                        Text("All time").tag(Period.all)
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.large)
                }
                ServiceBreakdown(period: period)
                ForEach(model.data.subscriptions.filter { !model.servers(in: $0.id).isEmpty }) { sub in subscription(sub) }
                if !own.isEmpty { ownServers }
            }
            .padding(36)
        }
        .sheet(item: $limiting) { target in
            switch target {
            case .server(let s): LimitSheet(name: s.name, current: model.data.limits[s.id]) { model.setLimit($0, server: s.id) }
            case .subscription(let s): LimitSheet(name: s.name, current: s.manualLimit) { model.setLimit($0, subscription: s.id) }
            }
        }
    }

    private var subtitle: String {
        switch period {
        case .today: "Used by this Mac today"
        case .month: "Used by this Mac this month"
        case .all: "Used by this Mac so far, with v2rayN's earlier totals"
        }
    }

    private var own: [Server] { model.data.servers.filter { s in !model.data.subscriptions.contains { $0.id == s.subscriptionID } } }
    private static let shades: [Color] = [.routeBlue, Color(red: 0.66, green: 0.83, blue: 1), Color(red: 0.17, green: 0.42, blue: 0.77), Color(red: 0.45, green: 0.86, blue: 0.86)]

    private func sorted(_ servers: [Server]) -> [Server] {
        servers.sorted { model.ledger.usage($0.id, .month).total > model.ledger.usage($1.id, .month).total }
    }

    private func subscription(_ sub: Subscription) -> some View {
        let servers = sorted(model.servers(in: sub.id)), a = model.allowance(for: sub)
        let here = model.counted(sub, .month), other = a.map { $0.fromProvider ? max(0, $0.used - here) : 0 } ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sub.name).foregroundStyle(.secondary)
                    Text(a.map { "\(formatBytes($0.left)) left" } ?? "\(formatBytes(model.counted(sub, period))) used").font(.title.bold())
                        .foregroundStyle(a?.isLow == true ? Color.fair : .primary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let a { Text("\(formatBytes(a.used)) of \(formatBytes(a.limit)) used") }
                    if let e = sub.expires { Text(e < .now ? "Ended \(e.formatted(date: .abbreviated, time: .omitted))" : "Until \(e.formatted(date: .abbreviated, time: .omitted))") }
                    if a?.fromProvider != true { Button(sub.manualLimit == nil ? "Set a limit" : "Change limit") { limiting = .subscription(sub) } }
                }
                .foregroundStyle(.secondary)
            }
            if let a {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(servers.enumerated()), id: \.element.id) { i, s in
                            shade(i).frame(width: width(model.ledger.usage(s.id, .month).total, a, geo.size.width))
                        }
                        Color.routeOrange.frame(width: width(other, a, geo.size.width))
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: 14).background(.white.opacity(0.14)).clipShape(.capsule).accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                ForEach(Array(servers.enumerated()), id: \.element.id) { i, s in
                    line(s.name, shade(i), model.ledger.usage(s.id, period).total)
                }
                if other > 0, period == .month {
                    line("Not counted here", .routeOrange, other).help("Your other devices, or traffic from before you used Passage.")
                }
            }
        }
    }

    private var ownServers: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Added by you").foregroundStyle(.secondary)
            ForEach(sorted(own)) { s in
                VStack(spacing: 8) {
                    HStack(spacing: 14) {
                        Text(s.name).font(.title3.weight(.semibold)).lineLimit(1)
                        Spacer()
                        if let a = model.allowance(for: s) {
                            Text("\(formatBytes(a.left)) left of \(formatBytes(a.limit))").foregroundStyle(a.isLow ? Color.fair : .secondary)
                        }
                        Button(model.data.limits[s.id] == nil ? "Set a limit" : "Change limit") { limiting = .server(s) }.buttonStyle(.glass)
                        Text(formatBytes(model.ledger.usage(s.id, period).total)).font(.title3.weight(.semibold)).monospacedDigit().frame(width: 84, alignment: .trailing)
                    }
                    if let a = model.allowance(for: s) { AllowanceBar(allowance: a) }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func shade(_ i: Int) -> Color { Self.shades[i % Self.shades.count] }
    private func width(_ bytes: Int64, _ a: Allowance, _ full: CGFloat) -> CGFloat {
        a.limit > 0 ? full * min(1, CGFloat(bytes) / CGFloat(max(a.limit, a.used))) : 0
    }

    private func line(_ name: String, _ color: Color, _ bytes: Int64) -> some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 12, height: 12)
            Text(name).lineLimit(1)
            Spacer()
            Text(bytes == 0 ? "Not used" : formatBytes(bytes)).fontWeight(.semibold).monospacedDigit()
        }
        .font(.title3).frame(height: 34)
    }
}

/// How much went through the server and how much went direct, and what it was for.
private struct ServiceBreakdown: View {
    @Environment(AppModel.self) private var model
    var period: Period
    @State private var opened: Set<String> = []

    var body: some View {
        let list = model.ledger.services(period)
        let server = list.reduce(0) { $0 + $1.server.total }, direct = list.reduce(0) { $0 + $1.direct.total }
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                figure("Through the server", server, .chartBlue)
                Spacer()
                figure("Direct", direct, .routeOrange, .trailing)
            }
            .accessibilityElement(children: .combine)
            if list.isEmpty {
                Text("Nothing counted yet. Connect, and services appear here as you use them.").foregroundStyle(.secondary)
            } else {
                GeometryReader { geo in bar(server, direct, of: server + direct, geo.size.width) }.frame(height: 14).accessibilityHidden(true)
                table("Services", list.map { Row(name: $0.name, server: $0.server.total, direct: $0.direct.total, speed: model.serviceSpeed[$0.id] ?? 0, service: $0.id) })
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            if !model.apps.isEmpty {
                table("Apps", apps).padding(.top, 20)
                Text("Approximate, since Passage opened. This list isn't saved.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private struct Row: Identifiable {
        var name: String, server: Int64, direct: Int64, speed: Int64
        /// Set for services, which open to show their sites.
        var service: String?
        var id: String { name }
    }

    /// The ten largest, and the rest as one.
    private var apps: [Row] {
        let all = model.apps.map { Row(name: $0.name, server: $0.server, direct: $0.direct, speed: $0.speed) }
        guard all.count > 11 else { return all }
        let rest = all[10...]
        return all[..<10] + [Row(name: "\(rest.count) more apps", server: rest.reduce(0) { $0 + $1.server },
                                 direct: rest.reduce(0) { $0 + $1.direct }, speed: rest.reduce(0) { $0 + $1.speed })]
    }

    private func table(_ title: String, _ rows: [Row]) -> some View {
        let largest = rows.map { $0.server + $0.direct }.max() ?? 1
        // Fixed widths rather than a Grid, so opening a service never moves the columns.
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Text("Now").frame(width: 84, alignment: .trailing)
                Text("Server").frame(width: 76, alignment: .trailing)
                Text("Direct").frame(width: 76, alignment: .trailing)
            }
            .font(.callout).foregroundStyle(.secondary)
            ForEach(rows) { r in
                row(r, largest: largest)
                if let service = r.service, opened.contains(service) { sites(service) }
            }
        }
    }

    /// The largest sites behind a service, and which apps used them.
    @ViewBuilder private func sites(_ service: String) -> some View {
        let all = model.sites[service] ?? [], shown = all.prefix(15), rest = all.dropFirst(15)
        ForEach(shown) { s in
            site(s.name, s.apps.prefix(2).joined(separator: ", ") + (s.apps.count > 2 ? " and \(s.apps.count - 2) more" : ""), s.server, s.direct)
        }
        if !rest.isEmpty {
            site("\(rest.count) more sites", "", rest.reduce(0) { $0 + $1.server }, rest.reduce(0) { $0 + $1.direct })
        }
        Text(all.isEmpty ? "No sites seen since Passage opened. Earlier ones aren't kept."
            : "Approximate, since Passage opened. Sites are never saved.")
            .font(.callout).foregroundStyle(.secondary).padding(.leading, 22).padding(.bottom, 8)
    }

    private func site(_ name: String, _ apps: String, _ server: Int64, _ direct: Int64) -> some View {
        HStack(spacing: 18) {
            HStack(spacing: 10) {
                Text(name).lineLimit(1).truncationMode(.middle).textSelection(.enabled).layoutPriority(1)
                Text(apps).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, 22).frame(maxWidth: .infinity, alignment: .leading)
            amount(server, .chartBlue).accessibilityLabel("Server \(formatBytes(server))")
            amount(direct, .routeOrange).accessibilityLabel("Direct \(formatBytes(direct))")
        }
        .monospacedDigit()
    }

    /// Opens and closes a service's sites.
    private func title(_ r: Row, _ service: String) -> some View {
        let open = opened.contains(service)
        return Button { opened.formSymmetricDifference([service]) } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 14).accessibilityHidden(true)
                Text(r.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(open ? "Hide sites" : "Show sites").accessibilityValue(open ? "Expanded" : "Collapsed")
    }

    private var note: String {
        let since = model.ledger.servicesSince.map { "Counted by service since \($0.formatted(date: .abbreviated, time: .omitted)). " } ?? ""
        return (period == .today ? "" : since) + "Apps that ignore the Mac's proxy settings aren't included."
    }

    private func row(_ s: Row, largest: Int64) -> some View {
        HStack(spacing: 18) {
            Group {
                if let service = s.service { title(s, service) } else { Text(s.name).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geo in bar(s.server, s.direct, of: largest, geo.size.width) }
                .frame(width: 130, height: 8).accessibilityHidden(true)
            Text(s.speed > 0 ? rate(s.speed) : "").foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
                .accessibilityLabel(s.speed > 0 ? "Now \(rate(s.speed))" : "Not in use now")
            amount(s.server, .chartBlue).accessibilityLabel("Server \(formatBytes(s.server))")
            amount(s.direct, .routeOrange).accessibilityLabel("Direct \(formatBytes(s.direct))")
        }
        .font(.title3).monospacedDigit()
    }

    private func amount(_ bytes: Int64, _ color: Color) -> some View {
        Text(bytes == 0 ? "–" : formatBytes(bytes)).fontWeight(.semibold).foregroundStyle(bytes == 0 ? .secondary : color).frame(width: 76, alignment: .trailing)
    }

    private func figure(_ title: String, _ bytes: Int64, _ color: Color, _ side: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: side, spacing: 0) {
            Text(title).foregroundStyle(.secondary)
            Text(formatBytes(bytes)).font(.title.bold()).foregroundStyle(color).monospacedDigit()
        }
    }

    private func bar(_ server: Int64, _ direct: Int64, of whole: Int64, _ full: CGFloat) -> some View {
        // Anything used at all stays visible.
        func width(_ bytes: Int64) -> CGFloat { bytes == 0 ? 0 : max(3, full * CGFloat(bytes) / CGFloat(max(whole, 1))) }
        return HStack(spacing: server > 0 && direct > 0 ? 2 : 0) {
            Color.routeBlue.frame(width: width(server))
            Color.routeOrange.frame(width: width(direct))
            Spacer(minLength: 0)
        }
        .frame(width: full, alignment: .leading).background(.white.opacity(0.1)).clipShape(.capsule)
    }
}

// MARK: - Sites

struct SitesPage: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var wrong = false

    var body: some View {
        let r = model.data.routing
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                PageTitle(title: "Sites", subtitle: r.smart ? "Click a site to move it to the other line." : "These choices apply when you switch back to Smart.") { ModePicker() }
                lane("Through the server", .routeBlue, .chartBlue, via: true)
                lane("Direct", .routeOrange, .routeOrange, via: false)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Site", text: $text, prompt: Text("example.com")).textFieldStyle(.roundedBorder).frame(width: 260)
                            .onSubmit { add(via: !r.restViaServer) }
                        Button("Add to server") { add(via: true) }
                        Button("Add to direct") { add(via: false) }
                    }
                    .controlSize(.large).buttonStyle(.glass)
                    if wrong { Text("Enter a site like example.com.").foregroundStyle(Color.lost) }
                }
            }
            .padding(36)
        }
    }

    private func lane(_ title: String, _ line: Color, _ ink: Color, via: Bool) -> some View {
        let r = model.data.routing
        return VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(ink)
            Capsule().fill(line).frame(height: 10)
            Flow(spacing: 10) {
                ForEach(r.rules.filter { $0.viaServer == via }) { rule in
                    chip(rule.domain, via) { model.setRouting { x in
                        if let i = x.rules.firstIndex(of: rule) { x.rules[i].viaServer.toggle() }
                    } }
                    .contextMenu { Button("Remove \(rule.domain)", role: .destructive) { model.setRouting { $0.rules.removeAll { $0 == rule } } } }
                }
                ForEach(Service.all.filter { r.viaServer($0) == via }) { service in
                    chip(service.name, via) { model.setRouting { $0.move(service) } }
                }
                if !r.region.isEmpty, r.regionDirect != via {
                    chip("Sites in \(Locale.current.localizedString(forRegionCode: r.region) ?? r.region)", via) { model.setRouting { $0.regionDirect.toggle() } }
                }
                if r.restViaServer == via { chip("Everything else", via) { model.setRouting { $0.restViaServer.toggle() } } }
                if !via { Text("Home network").padding(.horizontal, 6).frame(height: 28).foregroundStyle(.secondary).help("Always direct") }
            }
        }
    }

    private func chip(_ name: String, _ via: Bool, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).buttonStyle(.glass).controlSize(.large).help(via ? "Move to direct" : "Move to the server")
    }

    private func add(via: Bool) {
        guard let domain = SiteRule.cleanDomain(text) else { wrong = true; return }
        wrong = false
        text = ""
        model.setRouting { r in
            r.rules.removeAll { $0.domain == domain }
            r.rules.append(SiteRule(domain: domain, viaServer: via))
        }
    }
}

/// Lays children out in rows, wrapping like text.
struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        return CGSize(width: proposal.width ?? place(subviews, .infinity).width, height: place(subviews, width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, place(subviews, bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ views: Subviews, _ width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            widest = max(widest, x - spacing)
            row = max(row, s.height)
        }
        return (points, widest, y + row)
    }
}

// MARK: - Activity

struct ActivityPage: View {
    @Environment(AppModel.self) private var model
    @State private var showLog = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageTitle(title: "Activity", subtitle: "What Passage has done since it opened.") {
                    Toggle("Xray log", isOn: $showLog).toggleStyle(.switch)
                }
                if showLog {
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        Text(model.coreLog.isEmpty ? "The log is empty." : model.coreLog.suffix(200).joined(separator: "\n"))
                            .font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if model.events.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.events.reversed()) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 18) {
                                Text(e.date, format: .dateTime.hour().minute()).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .leading)
                                Text(e.text).textSelection(.enabled)
                            }
                            .font(.title3)
                        }
                    }
                }
            }
            .padding(36)
        }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
    @State private var removing: Subscription?

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: $atLogin).onChange(of: atLogin) { _, on in
                    guard on != (SMAppService.mainApp.status == .enabled) else { return }
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
                        loginProblem = error.localizedDescription
                        atLogin = !on
                    }
                }
                if let loginProblem { Text(loginProblem).foregroundStyle(Color.lost) }
                Picker("Your country", selection: Binding(get: { model.data.routing.region }, set: { v in model.setRouting { $0.region = v } })) {
                    Text("None").tag("")
                    ForEach(Self.regions, id: \.code) { Text($0.name).tag($0.code) }
                }
                .help("Smart can treat sites in this country differently. Choose how in Sites.")
            }
            Section {
                ForEach(model.data.subscriptions) { sub in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sub.name)
                            Text(detail(sub)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { removing = sub }
                    }
                }
                HStack {
                    Button("Add") { Navigator.shared.adding = true }
                    if !model.data.subscriptions.isEmpty {
                        Button(model.isUpdating ? "Updating" : "Update now") { Task { await model.updateSubscriptions() } }.disabled(model.isUpdating)
                    }
                }
            } header: { Text("Subscriptions") } footer: { Text("Passage updates these twice a day.") }
            Section {
                LabeledContent("Site lists") {
                    HStack {
                        Text(model.listsUpdated.map { "Updated \($0.formatted(.relative(presentation: .named)))" } ?? "Not downloaded yet")
                        Button(model.isUpdatingLists ? "Updating" : "Update now") { Task { await model.updateLists() } }.disabled(model.isUpdatingLists)
                    }
                }
            } footer: { Text("Smart uses these to recognize services and countries. Passage updates them every week.") }
            Section("About") {
                LabeledContent("Passage", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development")
                LabeledContent("Files") { Button("Show in Finder") { NSWorkspace.shared.open(model.paths.home) } }
            }
        }
        .formStyle(.grouped).navigationTitle("Settings")
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let s = removing { model.remove(subscription: s.id) } }
        } message: { Text("Its servers are removed too.") }
    }

    private func detail(_ sub: Subscription) -> String {
        let n = model.servers(in: sub.id).count
        return "\(n) server\(n == 1 ? "" : "s"), " + (sub.updated.map { "updated \($0.formatted(.relative(presentation: .named)))" } ?? "not updated yet")
    }

    private static let regions: [(code: String, name: String)] = Locale.Region.isoRegions
        .filter { $0.identifier.count == 2 && $0.identifier.allSatisfy(\.isLetter) }
        .compactMap { r in Locale.current.localizedString(forRegionCode: r.identifier).map { (r.identifier, $0) } }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
}
