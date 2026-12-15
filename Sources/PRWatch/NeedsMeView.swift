import SwiftUI

@MainActor
enum WorkBoard {
    static func items(_ store: PRStore, _ plans: PlanStore, _ projects: ProjectStore, _ agents: AgentStore) -> [WorkItem] {
        workItems(prs: store.pullRequests, plans: plans.plans.map { (plan: $0, items: plans.items($0)) },
                  worktrees: projects.visibleProjects, sessions: agents.sessions, now: Date())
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
            let tag = [showDesk ? item.desk.label : nil, item.planItem?.row.displayLabel].compactMap { $0 }
            WorkItemRow(item: item, tag: tag.isEmpty ? nil : tag.joined(separator: " · "))
                .padding(.horizontal, 12)
            Divider().padding(.leading, 12)
        }
    }
}

/// A work item through the row view of its most specific part: the PR, else the plan row, else
/// the branch, else the agent.
struct WorkItemRow: View {
    let item: WorkItem
    var tag: String? = nil
    @Environment(PlanStore.self) private var plans
    @State private var expanded = false

    var body: some View {
        let reason = ReasonLine(text: item.reason, tier: item.tier)
        if let pr = item.pr {
            PRRow(pr: pr, reason: reason, tag: tag)
        } else if let plan = item.plan, let planItem = item.planItem {
            // Ready and waiting rows are so by readiness, which the row's badges already show.
            PlanItemRow(plan: plan, item: planItem, items: plans.items(plan), expanded: expanded,
                        toggle: { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } },
                        reason: item.tier == .now || item.tier == .agents ? reason : nil)
        } else if let worktree = item.worktree {
            ProjectRow(project: worktree, reason: reason).padding(.vertical, 4)
        } else if let session = item.agents.first {
            AgentRow(session: session, reason: reason).padding(.vertical, 4)
        }
    }
}

/// ⌘1… for the sidebar; ⌘2 is kept for an Out of sync entry.
struct GoCommands: Commands {
    let plans: PlanStore
    @FocusedBinding(\.sidebarSelection) private var selection

    var body: some Commands {
        CommandMenu("Go") {
            go("Needs me", .needsMe, "1")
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
