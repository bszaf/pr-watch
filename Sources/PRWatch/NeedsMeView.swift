import SwiftUI

@MainActor
enum WorkBoard {
    static func items(_ store: PRStore, _ plans: PlanStore, _ projects: ProjectStore, _ agents: AgentStore,
                      _ linear: LinearStore) -> [WorkItem] {
        workItems(prs: store.pullRequests, plans: plans.plans.map { (plan: $0, items: plans.items($0)) },
                  worktrees: projects.visibleProjects, sessions: agents.sessions, now: Date(),
                  linear: linear.data, merged: merged(store))
    }

    static func sync(_ items: [WorkItem], _ plans: PlanStore, _ linear: LinearStore,
                     ignored: [String]) -> (shown: [SyncIssue], ignored: [SyncIssue]) {
        partitionIgnored(syncIssues(items: items, plans: plans.plans, linear: linear.data, now: Date()), ignored: Set(ignored))
    }

    /// My merges of the last two weeks, from the activity feed.
    static func merged(_ store: PRStore) -> [MergedPR] {
        let since = Date().addingTimeInterval(-14 * 86400)
        return store.activity.filter { $0.kind == .merged && $0.mine == true && $0.date > since }
            .map { MergedPR(ref: "\($0.repo)#\($0.number)".lowercased(), title: $0.title, date: $0.date) }
    }

    /// Ticket ids to ask Linear about: on open work, and on merged rows and my recent merges.
    static func referencedTickets(_ store: PRStore, _ plans: PlanStore, _ projects: ProjectStore, _ agents: AgentStore,
                                  _ linear: LinearStore) -> (live: [String], merged: [String]) {
        let items = items(store, plans, projects, agents, linear)
        let keys = knownTicketKeys(prs: store.pullRequests, plans: plans.plans, linear: linear.data)
        let live = items.filter { $0.merged == nil }.flatMap { [$0.ticket, $0.prTicket] }.compactMap { $0 }
            + projects.visibleProjects.compactMap { p in p.branch.flatMap { ticketId(title: nil, branch: $0, keys: keys) } }
        let rows = plans.plans.flatMap { plan in plans.items(plan).filter { $0.readiness == nil }.compactMap { $0.row.ticket?.uppercased() } }
        let merges = merged(store).compactMap { ticketId(title: $0.title, branch: nil, keys: keys) }
        return (live, rows + merges)
    }
}

extension AttentionTier {
    var color: Color {
        switch self {
        case .now: .orange
        case .ready: .green
        case .agents: .blue
        case .waiting: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .now: "exclamationmark.circle.fill"
        case .ready: "arrow.up.forward.circle.fill"
        case .agents: "gearshape.2.fill"
        case .waiting: "hourglass"
        }
    }
}

/// Why a row is in Needs me, in its tier's color.
struct ReasonLine: View {
    let text: String
    let tier: AttentionTier

    var body: some View {
        Text(text).foregroundStyle(tier.color).lineLimit(1)
    }
}

/// The work items by attention tier, either grouped by desk or as one interleaved list.
struct NeedsMeView: View {
    let items: [WorkItem]
    let open: (SidebarItem) -> Void
    @Environment(PRStore.self) private var store
    @Environment(PlanStore.self) private var plans
    @Environment(AgentStore.self) private var agents
    @AppStorage("needsMeMode") private var mode = Mode.byDesk
    @State private var more: Set<String> = []

    enum Mode: String, CaseIterable, Identifiable {
        case byDesk = "By desk", all = "All"
        var id: String { rawValue }
    }

    /// Rows a lower tier shows per desk in By desk mode before "Show N more".
    static let cap = 3

    struct DeskGroup: Identifiable {
        let id: String
        let title: String
        let target: SidebarItem
        let items: [WorkItem]
    }

    var body: some View {
        let groups = needsMeOrder(items)
        Group {
            if let error = store.lastError, store.pullRequests.isEmpty {
                ContentUnavailableView {
                    Label("Can't load PRs", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                }
            } else if groups.isEmpty {
                ContentUnavailableView("Nothing needs you", systemImage: "checkmark.circle",
                                       description: Text("No open work right now."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            Label("\(group.tier.title) · \(group.items.count)", systemImage: group.tier.symbol)
                                .font(.subheadline.weight(.semibold)).foregroundStyle(group.tier.color)
                                .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 2)
                            if mode == .all {
                                rows(group.items, showDesk: true)
                            } else {
                                ForEach(desks(group.items, tier: group.tier)) { desk in
                                    deskSection(desk, tier: group.tier)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .navigationTitle("Needs me")
        .navigationSubtitle(subtitle(groups))
        .toolbar {
            ToolbarItem {
                Picker("Group", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Group each tier by desk, or one list with the desks taking turns")
            }
        }
    }

    private func subtitle(_ groups: [TierGroup]) -> String {
        let count = { (t: AttentionTier) in groups.first { $0.tier == t }?.items.count ?? 0 }
        let merged = dailyProgress(activity: store.activity, prs: store.pullRequests, agents: agents.sessions, now: Date()).merged
        return "\(count(.now)) now · \(count(.ready)) ready to move · \(merged) merged today"
    }

    /// One group per plan (in sidebar order), then Solo, then Reviews. Ids carry the tier: the
    /// LazyVStack drops views whose identity repeats in another tier.
    private func desks(_ items: [WorkItem], tier: AttentionTier) -> [DeskGroup] {
        var out = plans.plans.compactMap { plan -> DeskGroup? in
            let list = items.filter { $0.desk == .project && $0.plan?.id == plan.id }
            return list.isEmpty ? nil : DeskGroup(id: "\(tier.rawValue)/project:\(plan.id)", title: "Project · \(plan.title)",
                                                  target: .project(plan.id), items: list)
        }
        let solo = items.filter { $0.desk == .solo }
        if !solo.isEmpty { out.append(DeskGroup(id: "\(tier.rawValue)/solo", title: "Solo", target: .soloPRs, items: solo)) }
        let reviews = items.filter { $0.desk == .review }
        if !reviews.isEmpty {
            out.append(DeskGroup(id: "\(tier.rawValue)/review", title: "Reviews", target: .reviewsRequested, items: reviews))
        }
        return out
    }

    @ViewBuilder private func deskSection(_ desk: DeskGroup, tier: AttentionTier) -> some View {
        let capped = tier != .now && !more.contains(desk.id) && desk.items.count > Self.cap
        Button { open(desk.target) } label: {
            HStack(spacing: 4) {
                Text(desk.title.uppercased())
                Text("\(desk.items.count)").monospacedDigit()
                Image(systemName: "chevron.right").imageScale(.small)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(desk.title)")
        .linkCursor()
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
        rows(capped ? Array(desk.items.prefix(Self.cap)) : desk.items, showDesk: false)
        if capped {
            Button("Show \(desk.items.count - Self.cap) more") { more.insert(desk.id) }
                .buttonStyle(.link).font(.caption)
                .padding(.horizontal, 12).padding(.vertical, 4)
        }
    }

    private func rows(_ list: [WorkItem], showDesk: Bool) -> some View {
        ForEach(list) { item in
            WorkRow(item: item, tag: showDesk ? item.desk.label : nil).padding(.horizontal, 6)
            Divider().padding(.leading, 12)
        }
    }
}

/// One work item: status glyphs, title, a ref line, a reason line, the link strip and its actions.
/// A click selects it for the inspector.
struct WorkRow: View {
    let item: WorkItem
    var tag: String? = nil
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @Environment(WorkSelection.self) private var selection

    var body: some View {
        HStack(spacing: 10) {
            // StatusIcons' three slots, so titles line up whatever the row's kind.
            glyphs.frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title).lineLimit(1)
                    badges
                }
                Text(verbatim: refLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !item.reasons.isEmpty {
                    ReasonLine(text: item.reason, tier: item.tier).font(.caption)
                }
            }
            Spacer(minLength: 6)
            LinkStripView(item: item)
            actions
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(selection.id == item.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { selection.show(item.id) }
        .contextMenu {
            if let path = item.worktree?.path ?? item.agents.first?.cwd {
                Button("Open in Terminal") { TerminalLauncher.open(path: path, settings: projects.settings) }
                Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
            }
        }
    }

    @ViewBuilder private var glyphs: some View {
        if let pr = item.pr {
            StatusIcons(pr: pr)
        } else if let pi = item.planItem {
            Image(systemName: pi.status == .done ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 13)).foregroundStyle(pi.status.color).frame(width: 16).help(pi.status.label)
        } else if let worktree = item.worktree {
            FolderIcon(path: worktree.path)
        } else if let session = item.agents.first {
            AgentStateIcon(state: session.state, help: session.stateHelp)
        } else if let issue = item.issue {
            Image(systemName: issue.symbol).font(.system(size: 13)).foregroundStyle(issue.color).frame(width: 16)
                .help("Linear: \(issue.state.name)")
        }
    }

    @ViewBuilder private var badges: some View {
        if let pr = item.pr {
            if pr.isDraft { capsule("Draft", .secondary).help("This PR is a draft") }
            if let badge = relationBadge(pr) { capsule(badge.text, badge.color) }
            if pr.unresolvedThreads > 0 {
                let awaiting = pr.awaitingMyReply > 0
                Label("\(pr.unresolvedThreads)", systemImage: "bubble.left.and.bubble.right.fill")
                    .labelStyle(.titleAndIcon).font(.caption2)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background((awaiting ? Color.orange : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(awaiting ? Color.orange : Color.secondary)
                    .help(awaiting
                          ? "\(pr.awaitingMyReply) unresolved comment(s) awaiting your reply"
                          : "\(pr.unresolvedThreads) unresolved conversation(s)")
            }
        }
        if let pi = item.planItem {
            if pi.row.next == true, pi.status != .done { capsule("next", .accentColor) }
            if pi.closed { capsule("closed", .red) }
        }
        if item.pr == nil, let changed = item.worktree?.changedFiles, changed > 0 {
            capsule("\(changed) changed", .orange).help("\(changed) uncommitted file(s)")
        }
        if item.planItem == nil, item.pr == nil, item.issue != nil, item.plan != nil {
            capsule("not in plan", .orange).help("In this plan's Linear project, with no row in the plan")
        }
    }

    /// Why this PR is here — most-specific reason wins (skip "authored", my PRs need no badge).
    private func relationBadge(_ pr: PullRequest) -> (text: String, color: Color)? {
        if pr.relations.contains(.reviewDirect) { return ("review: you", .blue) }
        if pr.relations.contains(.reviewTeam) { return ("review: team", .purple) }
        if pr.relations.contains(.mentioned) { return ("mentioned", .orange) }
        if pr.relations.contains(.watched) { return ("watching", .secondary) }
        return nil
    }

    private var refLine: String {
        var parts: [String] = [tag].compactMap { $0 }
        if let plan = item.plan, let pi = item.planItem {
            let lane = pi.row.lane.map { id in plan.file.lanes?.first { $0.id == id }?.name ?? id }
            parts += [pi.row.displayLabel, pi.status.label, lane].compactMap { $0 }
        }
        if let ticket = item.ticket ?? item.prTicket { parts.append(ticket) }
        if let pr = item.pr {
            parts.append("\(pr.repo) \(pr.ref)")
            if !pr.author.isEmpty { parts.append("@\(pr.author)") }
        } else if let n = item.planItem?.row.pr {
            parts.append("#\(n)")
        } else if let worktree = item.worktree {
            parts.append([worktree.repo ?? worktree.name, worktree.branch].compactMap { $0 }.joined(separator: " "))
        } else if let session = item.agents.first {
            parts.append([session.folder, session.branch].compactMap { $0 }.joined(separator: " "))
        } else if let project = item.issue?.project, item.plan == nil {
            parts.append(project.name)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        if let session = item.agents.first(where: { $0.state != .inactive }) {
            AgentStateBadge(session: session)
                .help("Agent: \(session.displayTitle) — \(session.stateHelp)")
        }
        if let pr = item.pr, pr.isMine, pr.needsAgent, agents.liveSession(for: pr) != nil || item.worktree != nil {
            Button {
                Task {
                    await AgentHandoff.send(prompt: agentPrompt(for: pr), session: agents.liveSession(for: pr),
                                            path: projects.project(for: pr)?.path, settings: projects.settings)
                }
            } label: { Image(systemName: "paperplane.fill") }
            .buttonStyle(.borderless).foregroundStyle(.orange)
            .help("Send to agent: \(agentPrompt(for: pr))")
            .linkCursor()
        } else if item.pr == nil, item.planItem == nil, let worktree = item.worktree {
            Button {
                Task {
                    await AgentHandoff.send(prompt: agentPrompt(for: worktree), session: agents.liveSession(inFolder: worktree.path),
                                            path: worktree.path, settings: projects.settings)
                }
            } label: { Image(systemName: "paperplane") }
            .buttonStyle(.borderless)
            .help("Send to agent: \(agentPrompt(for: worktree))")
            .linkCursor()
        }
        if let worktree = item.worktree {
            Button { TerminalLauncher.open(path: worktree.path, settings: projects.settings) } label: {
                Label(worktree.name, systemImage: "terminal").labelStyle(.titleAndIcon).font(.caption).lineLimit(1)
            }
            .buttonStyle(.plain).foregroundStyle(.blue)
            .help("Open worktree in terminal: \(worktree.path)")
            .linkCursor()
        } else if item.pr == nil, let session = item.agents.first {
            Button {
                Task { await TerminalLauncher.focusOrOpen(tty: session.tty, path: session.cwd, settings: projects.settings) }
            } label: { Image(systemName: session.tty == nil ? "terminal" : "terminal.fill") }
            .buttonStyle(.borderless).help(session.terminalHelp).linkCursor()
        }
        if let plan = item.plan, let pi = item.planItem {
            PlanLinks(plan: plan, item: pi)
        }
        if let pr = item.pr, item.planItem?.pr == nil {
            Button { if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) } } label: {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.borderless).help("Open on \(pr.provider.label)").linkCursor()
        } else if item.pr == nil, item.planItem == nil, let issue = item.issue, let url = URL(string: issue.url) {
            Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.square") }
                .buttonStyle(.borderless).help("Open \(issue.identifier) in Linear").linkCursor()
        }
    }

    private func capsule(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

struct GoCommands: Commands {
    let plans: PlanStore
    @FocusedBinding(\.sidebarSelection) private var selection

    var body: some Commands {
        CommandMenu("Go") {
            go("Needs me", .needsMe, "1")
            go("Out of sync", .outOfSync, "2")
            go(plans.plans.first?.title ?? "Projects", .project(plans.plans.first?.id ?? ""), "3")
            go("Solo work", .soloPRs, "4")
            go("Reviews", .reviewsRequested, "5")
            go("Control center", .agents, "6")
            go("Activity", .activity, "7")
        }
    }

    private func go(_ title: String, _ item: SidebarItem, _ key: KeyEquivalent) -> some View {
        Button(title) { selection = item.rawValue }
            .keyboardShortcut(key)
            .disabled(selection == nil)
    }
}
