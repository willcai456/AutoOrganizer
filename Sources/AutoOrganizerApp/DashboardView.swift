import SwiftUI
import OrganizerCore

struct StatTile: View {
    var title: String
    var value: String
    var detail: String = ""
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).foregroundStyle(tint).lineLimit(1)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct DashboardView: View {
    @EnvironmentObject var model: AppModel

    var organizedTotal: String {
        let values = model.config.destinations.map { model.counts[$0.id]?.0 }
        guard !values.isEmpty, values.allSatisfy({ $0 != nil }) else { return "—" }
        return values.compactMap { $0 }.reduce(0, +).formatted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                    StatTile(title: "Emby", value: model.emby?.connected == true ? "Connected" : (model.emby == nil ? "Checking…" : "Offline"),
                             detail: model.emby.map { $0.connected ? "\($0.server) \($0.version)" : ($0.error ?? "") } ?? model.config.embyURL,
                             tint: model.emby?.connected == true ? .green : .orange)
                    StatTile(title: "Needs review", value: "\(model.queue.count)", tint: model.queue.isEmpty ? .primary : .orange)
                    StatTile(title: "Organized media files", value: organizedTotal)
                    StatTile(title: "Last scan", value: model.lastScan?.formatted(date: .omitted, time: .shortened) ?? "Never",
                             detail: model.nextRun.map { "Next scheduled check \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Schedule off")
                }

                GroupBox("Quark") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.config.quark.dryRun {
                            Label("Dry run is on: checks read and decide but never press Download.", systemImage: "eye")
                                .foregroundStyle(.orange)
                        }
                        if let r = model.lastQuark {
                            Label(r.state.rawValue, systemImage: r.state == .error ? "xmark.octagon" : (r.state == .needsAttention ? "exclamationmark.triangle" : "checkmark.circle"))
                                .foregroundStyle(r.state == .error ? .red : (r.state == .needsAttention ? .orange : .green))
                            Text(r.detail).textSelection(.enabled).font(.callout)
                        } else {
                            Text("No Quark check has run since the app started.").foregroundStyle(.secondary)
                        }
                        if !model.quarkLog.isEmpty {
                            DisclosureGroup("Steps (\(model.quarkLog.count))") {
                                ForEach(Array(model.quarkLog.enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()) }
                            }
                        }
                        if !model.quarkChoices.isEmpty {
                            Divider()
                            Text("Your call").font(.headline)
                            ForEach(model.quarkChoices, id: \.row.name) { d in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack { Text(d.row.name).bold(); Text(d.verdict.label).font(.caption).foregroundStyle(.secondary) }
                                        Text(d.why).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                    Spacer()
                                    if d.verdict != .ignored {
                                        Button("Download anyway") { if let e = model.performQuarkChoice(name: d.row.name, download: true) { model.alert = e } }
                                        Button("Don't download") { if let e = model.performQuarkChoice(name: d.row.name, download: false) { model.alert = e } }
                                    }
                                }
                            }
                        }
                        if !model.transfers.isEmpty {
                            Divider()
                            Text("Active Quark downloads").font(.headline)
                            ForEach(model.transfers, id: \.self) { t in
                                HStack { Text(t.filename).lineLimit(1); Spacer(); Text(ByteCountFormatter.string(fromByteCount: t.receivedBytes, countStyle: .file)).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Download sources") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.config.sources) { s in
                            let status = model.sourceStatus.first { $0.source.id == s.id }
                            let available = MediaFS.isDirectory(s.url)
                            HStack {
                                Image(systemName: available ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(available ? .green : .orange)
                                VStack(alignment: .leading) {
                                    Text(s.name)
                                    Text(s.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer()
                                if let status { Text(status.state == .scanned ? "\(status.discovered) new" : status.state.rawValue).foregroundStyle(.secondary) }
                                else if !available { Text("Unavailable").foregroundStyle(.orange) }
                            }
                        }
                    }.padding(6)
                }

                GroupBox("Emby libraries") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(model.config.destinations) { d in
                            GridRow {
                                Text(d.name)
                                Text(d.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                switch model.counts[d.id] {
                                case .some((let n?, _)): Text("\(n) files").monospacedDigit()
                                case .some((nil, let err)): Text("Unreadable").foregroundStyle(.orange).help(err ?? "")
                                default: Text("…").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.padding(6)
                }
            }
            .padding(20)
        }
        .navigationTitle("Dashboard")
    }
}

struct ReportsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(model.reports) { r in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(r.type).font(.headline)
                    Spacer()
                    Text(r.state.rawValue).font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(color(r.state).opacity(0.15), in: Capsule())
                        .foregroundStyle(color(r.state))
                    Text(r.time.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Text(r.detail).font(.callout).textSelection(.enabled)
            }
            .padding(.vertical, 4)
        }
        .navigationTitle("Reports")
        .overlay { if model.reports.isEmpty { ContentUnavailableView("No reports yet", systemImage: "tray") } }
    }

    func color(_ s: ReportState) -> Color {
        switch s { case .complete: return .green; case .needsAttention: return .orange; case .error: return .red; case .downloading: return .blue }
    }
}
