import SwiftUI
import UserNotifications

@main
struct PRWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: PRStore
    @State private var projects: ProjectStore
    @State private var agents: AgentStore
    @State private var plans: PlanStore
    @State private var hookContext: HookContextExporter
    @State private var linear: LinearStore
    @State private var syncWatch: SyncWatch

    init() {
        let settings = AppSettings()
        let store = PRStore(settings: settings)
        let projects = ProjectStore(settings: settings)
        let agents = AgentStore(settings: settings)
        let plans = PlanStore(settings: settings, prs: store)
        let hookContext = HookContextExporter(prs: store, plans: plans, projects: projects, agents: agents)
        let linear = LinearStore(settings: settings)
        let syncWatch = SyncWatch(prs: store, plans: plans, projects: projects, agents: agents, linear: linear)
        store.onRefresh = { plans.afterRefresh(); hookContext.export(); syncWatch.check() }
        linear.onRefresh = { syncWatch.check() }
        linear.referenced = { WorkBoard.referencedTickets(store, plans, projects, agents, linear) }
        linear.projects = { plans.plans.compactMap(\.file.linearProject) }
        agents.onPRCreated = { Task { await store.refresh() } }
        HookInstaller.refreshHelper()
        _store = State(initialValue: store)
        _projects = State(initialValue: projects)
        _agents = State(initialValue: agents)
        _plans = State(initialValue: plans)
        _hookContext = State(initialValue: hookContext)
        _linear = State(initialValue: linear)
        _syncWatch = State(initialValue: syncWatch)
    }

    var body: some Scene {
        WindowGroup("PR Watch", id: "PR Watch") {
            ContentView()
                .environment(store)
                .environment(projects)
                .environment(agents)
                .environment(plans)
                .environment(linear)
                .frame(minWidth: 820, idealWidth: 920, minHeight: 520, idealHeight: 680)
                .task { store.start() }
                .task { await projects.scan(); projects.start() }
                .task { agents.start() }
                .task { plans.start() }
                .task { hookContext.start() }
                .task { linear.start() }
        }
        .windowResizability(.contentMinSize)
        .commands { GoCommands(plans: plans) }

        MenuBarExtra {
            MenuBarView()
                .environment(store)
                .environment(agents)
                .environment(plans)
                .environment(projects)
                .environment(linear)
        } label: {
            Label(menuBarCount, systemImage: agents.sessions.contains { $0.state == .waiting }
                  ? "hand.raised.fill" : "checklist")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(store)
                .environment(projects)
                .environment(agents)
                .environment(plans)
                .environment(linear)
        }
    }

    private var menuBarCount: String {
        let n = WorkBoard.items(store, plans, projects, agents, linear).filter { $0.tier == .now }.count
        return n == 0 ? "" : "\(n)"
    }
}

/// Owns UNUserNotifications setup + click handling (opens the PR in the browser).
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            // The callback arrives on a background thread; the flag is read on main.
            Task { @MainActor in Notifier.useUserNotifications = granted }
        }
    }

    // Show banners even while the app is frontmost.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // Clicking a banner opens the PR.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let urlString = response.notification.request.content.userInfo["url"] as? String,
           let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        completionHandler()
    }
}
