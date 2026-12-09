import SwiftUI
import OrganizerCore

@main
struct AutoOrganizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Auto Organizer", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1100, height: 760)

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.busy == nil ? "film.stack" : "arrow.triangle.2.circlepath")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // A home server keeps organizing on schedule after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.busy ?? "Idle")
        if !model.queue.isEmpty { Text("\(model.queue.count) item(s) need review") }
        if let next = model.nextRun { Text("Next check \(next.formatted(date: .omitted, time: .shortened))") }
        Divider()
        Button("Check local folders") { model.scanNow() }.disabled(model.busy != nil)
        Button("Check Quark now") { model.quarkNow() }.disabled(model.busy != nil)
        Divider()
        if let web = model.webAddresses.first {
            Button("Open web dashboard") { NSWorkspace.shared.open(URL(string: web)!) }
        }
        Button("Open Auto Organizer") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum SidebarItem: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard", review = "Review", reports = "Reports", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.33percent"
        case .review: return "checklist"
        case .reports: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var section: SidebarItem? = .dashboard

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $section) { s in
                Label(s.rawValue, systemImage: s.icon)
                    .badge(s == .review ? model.queue.count : 0)
                    .tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            Group {
                if let err = model.startupError {
                    ContentUnavailableView("Could not open the database", systemImage: "exclamationmark.triangle", description: Text(err))
                } else {
                    switch section ?? .dashboard {
                    case .dashboard: DashboardView()
                    case .review: ReviewView()
                    case .reports: ReportsView()
                    case .settings: SettingsView(draft: model.config)
                    }
                }
            }
            .toolbar {
                ToolbarItemGroup {
                    if let busy = model.busy { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary) }
                    Button { if let e = model.scanNow() { model.alert = e } } label: { Label("Check local folders", systemImage: "folder.badge.gearshape") }
                        .disabled(model.busy != nil)
                    Button { if let e = model.quarkNow() { model.alert = e } } label: { Label("Check Quark", systemImage: "icloud.and.arrow.down") }
                        .disabled(model.busy != nil)
                }
            }
        }
        .onAppear { if model.config.needsSetup { section = .settings } }
        .alert("Auto Organizer", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.alert ?? "") }
    }
}
