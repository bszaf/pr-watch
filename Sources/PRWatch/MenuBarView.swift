import SwiftUI

struct MenuBarView: View {
    @Environment(PRStore.self) private var store
    @Environment(AgentStore.self) private var agents
    @Environment(PlanStore.self) private var plans
    @Environment(ProjectStore.self) private var projects
    @Environment(LinearStore.self) private var linear
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("menuLens") private var lens = Lens.all
    @AppStorage("sidebarRequest") private var sidebarRequest = ""

    enum Lens: String, CaseIterable, Identifiable {
        case all = "All", project = "Project", solo = "Solo", review = "Reviews"
        var id: String { rawValue }
        var desk: Desk? {
            switch self {
            case .all: nil
            case .project: .project
            case .solo: .solo
            case .review: .review
            }
        }
    }

    /// Past this many rows the list scrolls at a fixed height.
    private static let scrollAfter = 8

    var body: some View {
        let items = WorkBoard.items(store, plans, projects, agents, linear)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("PR Watch").font(.headline)
                Spacer()
                if store.isRefreshing { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
            Text(verbatim: todaySummary)
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.bottom, 6)

            lensChips(items)
                .padding(.horizontal, 12).padding(.bottom, 8)

            Divider()

            if let error = store.lastError, store.pullRequests.isEmpty {
                Text(error).font(.caption).foregroundStyle(.secondary)
                    .padding(12).frame(maxWidth: 320, alignment: .leading)
            } else {
                let groups = needsMeOrder(items.filter { lens.desk == nil || $0.desk == lens.desk })
                    .filter { $0.tier == .now || $0.tier == .ready }
                let rows = groups.reduce(0) { $0 + $1.items.count }
                if rows == 0 {
                    Text("Nothing needs you").foregroundStyle(.secondary).padding(12)
                } else if rows > Self.scrollAfter {
                    ScrollView { queue(groups) }.frame(height: 420)
                } else {
                    queue(groups)
                }
            }

            let outOfSync = WorkBoard.sync(items, plans, linear, ignored: store.settings.ignoredSync).shown.count
            if outOfSync > 0 {
                Divider()
                Button {
                    show(.outOfSync)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                        Text(verbatim: "Out of sync · \(outOfSync)").lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuRowButtonStyle())
                .help("Open the Out of sync list")
                .padding(.vertical, 2)
            }

            let live = agents.sessions.filter { $0.state != .inactive }
            if !live.isEmpty {
                Divider()
                Button {
                    show(.agents)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles").foregroundStyle(.secondary)
                        Text(verbatim: agentSummary(live)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuRowButtonStyle())
                .help("Open the control center")
                .padding(.vertical, 2)
            }

            Divider()

            VStack(spacing: 2) {
                menuButton("Refresh", "arrow.clockwise") { Task { await store.refresh() } }
                menuButton("Open Window", "macwindow") {
                    openWindow(id: "PR Watch")
                    NSApp.activate(ignoringOtherApps: true)
                    dismiss()
                }
                menuButton("Settings…", "gearshape") {
                    openSettings()
                    dismiss()
                }
                Divider().padding(.vertical, 2)
                menuButton("Quit PR Watch", "power") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
        }
        .frame(width: 340)
    }

    /// Counts are what needs me now under each lens.
    private func lensChips(_ items: [WorkItem]) -> some View {
        HStack(spacing: 4) {
            ForEach(Lens.allCases) { l in
                let n = items.filter { $0.tier == .now && (l.desk == nil || $0.desk == l.desk) }.count
                Button { lens = l } label: {
                    Text(verbatim: "\(l.rawValue) \(n)")
                        .font(.caption.weight(lens == l ? .semibold : .regular))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(lens == l ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func queue(_ groups: [TierGroup]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                Text(verbatim: "\(group.tier == .now ? "NEEDS YOU" : "READY") · \(group.items.count)")
                    .font(.caption2.weight(.semibold)).foregroundStyle(group.tier.color)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
                ForEach(group.items) { item in
                    Button { act(item) } label: {
                        HStack(spacing: 8) {
                            icon(item).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1)
                                HStack(spacing: 4) {
                                    Text(verbatim: meta(item)).foregroundStyle(.secondary)
                                    ReasonLine(text: item.reason, tier: item.tier)
                                }
                                .font(.caption).lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MenuRowButtonStyle())
                    .linkCursor()
                }
            }
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private func icon(_ item: WorkItem) -> some View {
        if let session = item.agents.first(where: { $0.state == .waiting }) ?? (item.pr == nil ? item.agents.first : nil) {
            AgentStateIcon(state: session.state)
        } else if let pr = item.pr {
            Text(pr.glyph)
        } else if item.planItem == nil, item.worktree == nil, let issue = item.issue {
            Image(systemName: issue.symbol).foregroundStyle(issue.color)
        } else {
            Image(systemName: item.worktree != nil ? "arrow.triangle.branch" : "point.3.connected.trianglepath.dotted")
                .foregroundStyle(.secondary)
        }
    }

    private func meta(_ item: WorkItem) -> String {
        let ref = item.pr.map { "\($0.repo) \($0.ref)" } ?? item.planItem?.row.displayLabel ?? item.worktree?.name ?? item.ticket
        return ([lens == .all ? item.desk.label : nil, ref].compactMap { $0 } + [""]).joined(separator: " · ")
    }

    /// A waiting agent is the thing to answer, so its terminal comes first.
    private func act(_ item: WorkItem) {
        if let session = item.agents.first(where: { $0.state == .waiting }) ?? (item.pr == nil ? item.agents.first : nil) {
            Task { await TerminalLauncher.focusOrOpen(tty: session.tty, path: session.cwd, settings: agents.settings) }
        } else if let url = item.pr.flatMap({ URL(string: $0.url) }) {
            NSWorkspace.shared.open(url)
        } else if let plan = item.plan {
            show(.project(plan.id))
            return
        } else if let worktree = item.worktree {
            TerminalLauncher.open(path: worktree.path, settings: agents.settings)
        } else if let url = item.issue.flatMap({ URL(string: $0.url) }) {
            NSWorkspace.shared.open(url)
        }
        dismiss()
    }

    private func show(_ entry: SidebarItem) {
        sidebarRequest = entry.rawValue
        openWindow(id: "PR Watch")
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
    }

    private func agentSummary(_ live: [AgentSession]) -> String {
        let count = { (s: AgentState) in live.filter { $0.state == s }.count }
        let parts = [(count(.waiting), "need you"), (count(.working), "working"), (count(.idle), "finished")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return "Agents · " + parts.joined(separator: ", ")
    }

    private var todaySummary: String {
        let p = dailyProgress(activity: store.activity, prs: store.pullRequests, agents: agents.sessions, now: Date())
        var parts = ["Today: \(p.merged) merged", "\(p.openMine) open"]
        if p.failingCI > 0 { parts.append("\(p.failingCI) red CI") }
        if p.agentsNeedYou > 0 { parts.append("\(p.agentsNeedYou) agent\(p.agentsNeedYou == 1 ? "" : "s") need you") }
        return parts.joined(separator: " · ")
    }

    private func menuButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowButtonStyle())
    }
}

/// A menu-item button style that highlights on hover — the popover (`.window`) menu-bar
/// style doesn't get the native menu's automatic hover selection.
private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : 0))
                        .padding(.horizontal, 5)
                )
                .onHover { hovering = $0 }
        }
    }
}
