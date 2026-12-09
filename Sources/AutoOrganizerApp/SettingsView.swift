import SwiftUI
import AppKit
import OrganizerCore
import QuarkAdapter

struct PathField: View {
    var title: String
    @Binding var path: String
    var directory = true

    var body: some View {
        HStack {
            TextField(title, text: $path).textFieldStyle(.roundedBorder)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = directory
                panel.canChooseFiles = !directory
                if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent() }
                if panel.runModal() == .OK, let url = panel.url { path = url.path }
            }
            Image(systemName: !path.isEmpty && FileManager.default.fileExists(atPath: path) ? "checkmark.circle" : "questionmark.circle")
                .foregroundStyle(!path.isEmpty && FileManager.default.fileExists(atPath: path) ? .green : .orange)
                .help(path.isEmpty ? "No folder chosen yet" : FileManager.default.fileExists(atPath: path) ? "Found" : "Not found right now (volume unmounted?)")
        }
    }
}

struct LabelsField: View {
    var title: String
    @Binding var labels: [String]
    var body: some View {
        TextField(title, text: Binding(get: { labels.joined(separator: ", ") },
                                       set: { labels = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State var draft: AppConfig
    @State private var axTrusted = QuarkDriver.isTrusted(prompt: false)
    @State private var embyTest: String?

    var minuteFormatter: (Int) -> String = { String(format: "%02d:%02d", $0 / 60, $0 % 60) }

    var body: some View {
        Form {
            if model.config.needsSetup {
                Section {
                    Label("Welcome! Choose the folder Quark downloads into, any other download folders, and a folder for each Emby library, then press Save. Nothing is scanned or moved until then.", systemImage: "folder.badge.questionmark")
                }
            }
            Section("Download sources") {
                ForEach($draft.sources) { $s in
                    VStack(alignment: .leading) {
                        HStack {
                            TextField("Name", text: $s.name)
                            Button(role: .destructive) {
                                draft.sources.removeAll { $0.id == s.id }
                            } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .disabled(!draft.canRemoveSource(id: s.id))
                                .help(draft.canRemoveSource(id: s.id)
                                      ? "Stop scanning this folder. Nothing in it is deleted."
                                      : "Quark downloads land here, so it can't be removed (change it under Quark first).")
                        }
                        PathField(title: "Folder", path: $s.path)
                        Toggle("Skip while anything below is still syncing", isOn: $s.skipWhileSyncing)
                    }.padding(.vertical, 4)
                }
                Button {
                    draft.addSource()
                } label: { Label("Add source folder", systemImage: "plus") }
                Text("Any folder of finished downloads can be a source, for example FireFly's hand-off folder (FireFly → Settings → 交给 AutoOrganizer 整理). Removing a source only stops scanning it; its files stay where they are.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Emby libraries") {
                Picker("Library layout", selection: Binding(get: { draft.layout }, set: { draft.setLayout($0) })) {
                    Text("Movies + TV Shows (2 libraries)").tag(LibraryLayout.simple)
                    Text("By category: Chinese / Foreign / Kids (6 libraries)").tag(LibraryLayout.categories)
                }
                Text(draft.layout == .simple
                     ? "Use this if your Emby has one Movies library and one TV Shows library. Downloads are only sorted into movie or TV."
                     : "Each download is also sorted by category. Two slots of the same kind may share a folder (e.g. Kids Movies and Movies), but category guesses then still decide when to ask you.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach($draft.destinations) { $d in
                    LabeledContent(d.name) { PathField(title: d.name, path: $d.path) }
                }
                TextField("Emby server URL", text: $draft.embyURL)
                HStack {
                    SecureField("Emby API key", text: $draft.embyAPIKey)
                    Button("Test") {
                        embyTest = "Connecting…"
                        let client = EmbyClient(baseURL: draft.embyURL, apiKey: draft.embyAPIKey)
                        Task {
                            do {
                                let items = try await client.libraryItems()
                                embyTest = "Connected: \(items.filter { $0.type == "Movie" }.count) movies, \(items.filter { $0.type == "Series" }.count) series."
                            } catch { embyTest = "Failed: \(error.localizedDescription)" }
                        }
                    }.disabled(draft.embyAPIKey.isEmpty)
                }
                Text(embyTest ?? "Create one in Emby → Settings → Advanced → API Keys. The Quark check then compares share names with every title Emby knows (other languages, original titles, TMDb IDs), so a renamed or translated share is not downloaded again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Automatic organization") {
                Stepper("Organize without asking when both scores are above \(draft.autoOrganizeThreshold)%", value: $draft.autoOrganizeThreshold, in: 50...99)
                Stepper("Wait until a download has been unchanged for \(draft.downloadSettleMinutes) min", value: $draft.downloadSettleMinutes, in: 0...60)
                Text("TV shows are also held until every episode is finished, and show folders in the Quark folder wait until Quark has no transfers left.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("ffprobe path (blank = auto-detect)", text: Binding(get: { draft.ffprobePath ?? "" }, set: { draft.ffprobePath = $0.isEmpty ? nil : $0 }))
                Text(FFProbe.locate(draft.ffprobePath).map { "Using \($0) for audio-language tags." } ?? "ffprobe not found: audio-language evidence is skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Schedule") {
                Toggle("Run checks on a schedule", isOn: $draft.schedule.enabled)
                Toggle("Include the Quark share check (runs before the local scan)", isOn: $draft.schedule.includeQuark)
                TextField("Time zone", text: $draft.schedule.timeZone)
                Stepper("First check \(minuteFormatter(draft.schedule.firstMinuteOfDay))", value: $draft.schedule.firstMinuteOfDay, in: 0...(24 * 60 - 30), step: 30)
                Stepper("Last check \(minuteFormatter(draft.schedule.lastMinuteOfDay))", value: $draft.schedule.lastMinuteOfDay, in: 0...(24 * 60 - 30), step: 30)
                Stepper("Every \(draft.schedule.intervalMinutes) minutes", value: $draft.schedule.intervalMinutes, in: 10...240, step: 10)
                Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
            }
            Section("Web dashboard") {
                Toggle("Serve the dashboard to the home network and Tailscale (no login)", isOn: $draft.web.enabled)
                TextField("Port", value: $draft.web.port, format: .number.grouping(.never))
                LabeledContent("Status", value: model.webStatus)
                ForEach(model.webAddresses, id: \.self) { address in
                    Link(address, destination: URL(string: address)!)
                }
                Text("Anyone who can reach this Mac on the network can open the dashboard and organize or dismiss items. Keep it to your home network and Tailscale; do not forward this port on your router.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Quark") {
                PathField(title: "Quark app", path: $draft.quark.appPath, directory: false)
                TextField("Share folder name", text: $draft.quark.shareFolderName)
                Picker("Downloads land in", selection: $draft.quark.downloadSourceID) {
                    ForEach(draft.sources) { Text($0.name).tag($0.id) }
                }
                Toggle("Dry run (read and decide, never press Download)", isOn: $draft.quark.dryRun)
                Toggle("Save a screenshot of each step", isOn: $draft.quark.saveAuditScreenshots)
                Toggle("Close Quark pop-ups (update notices, promotions) before each step", isOn: $draft.quark.dismissPopups)
                DisclosureGroup("On-screen labels") {
                    LabelsField(title: "Home", labels: $draft.quark.homeLabels)
                    LabelsField(title: "Refresh", labels: $draft.quark.refreshLabels)
                    LabelsField(title: "Download", labels: $draft.quark.downloadLabels)
                    LabelsField(title: "Confirm dialog", labels: $draft.quark.confirmLabels)
                    LabelsField(title: "Transfers", labels: $draft.quark.transferLabels)
                    LabelsField(title: "Empty folder", labels: $draft.quark.emptyStateLabels)
                    LabelsField(title: "Pop-up close buttons", labels: $draft.quark.popupCloseLabels)
                    LabelsField(title: "Pop-up “don't show again”", labels: $draft.quark.popupDontShowLabels)
                }
                HStack {
                    Button("Request Accessibility access") { _ = QuarkDriver.isTrusted(prompt: true) }
                    Text(axTrusted ? "Granted" : "Not granted").foregroundStyle(axTrusted ? .green : .orange)
                    Spacer()
                    Button("Export Quark accessibility map") { model.exportQuarkMap() }
                    Button("Open data folder") { NSWorkspace.shared.open(model.supportFolder) }
                }
                if !axTrusted {
                    Text("Still “Not granted” after switching it on? The list entry is probably from an older build. In System Settings → Privacy & Security → Accessibility, select AutoOrganizer, remove it with −, add /Applications/AutoOrganizer.app again with +, switch it on, then quit and reopen this app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !draft.problems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(draft.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                }
                .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Revert") { draft = model.config }.disabled(draft == model.config)
                Button("Save") { model.save(draft) }.buttonStyle(.borderedProminent).disabled(draft == model.config || !draft.problems.isEmpty)
            }
        }
        .formStyle(.grouped)
        .task {
            // Re-check while Settings is open, so granting access shows up without reopening.
            while !Task.isCancelled {
                axTrusted = QuarkDriver.isTrusted(prompt: false)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .navigationTitle("Settings")
    }
}
