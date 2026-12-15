import SwiftUI

/// A sidebar entry. `rawValue` is what `@SceneStorage` and the Go menu store.
enum SidebarItem: Hashable {
    case needsMe, project(String), soloPRs, soloBranches, reviewsRequested, reviewsOther, agents, activity

    init?(rawValue: String) {
        switch rawValue {
        case "needsMe": self = .needsMe
        case "soloPRs": self = .soloPRs
        case "soloBranches": self = .soloBranches
        case "reviewsRequested": self = .reviewsRequested
        case "reviewsOther": self = .reviewsOther
        case "agents": self = .agents
        case "activity": self = .activity
        case let s where s.hasPrefix("project:"): self = .project(String(s.dropFirst(8)))
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .needsMe: "needsMe"
        case .project(let id): "project:" + id
        case .soloPRs: "soloPRs"
        case .soloBranches: "soloBranches"
        case .reviewsRequested: "reviewsRequested"
        case .reviewsOther: "reviewsOther"
        case .agents: "agents"
        case .activity: "activity"
        }
    }
}

struct SidebarSelectionKey: FocusedValueKey { typealias Value = Binding<String> }

extension FocusedValues {
    var sidebarSelection: Binding<String>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}

struct ContentView: View {
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @Environment(PlanStore.self) private var plans
    @Environment(\.openSettings) private var openSettings
    @SceneStorage("sidebar") private var sidebar = SidebarItem.needsMe.rawValue
    /// Set by the menu-bar dropdown to open the window on an entry.
    @AppStorage("sidebarRequest") private var request = ""

    private var selection: Binding<SidebarItem?> {
        Binding(get: { SidebarItem(rawValue: sidebar) }, set: { if let item = $0 { sidebar = item.rawValue } })
    }

    var body: some View {
        let items = WorkBoard.items(store, plans, projects, agents)
        NavigationSplitView {
            sidebarList(items)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) { Divider(); footer }
                }
        } detail: {
            // Empty states size to their content; without this the detail column collapses.
            detail(items).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openSettings() } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
        }
        .focusedSceneValue(\.sidebarSelection, $sidebar)
        .onAppear(perform: takeRequest)
        .onChange(of: request) { takeRequest() }
        .onChange(of: plans.plans.map(\.id), initial: true) { _, ids in
            if case .project(let id)? = SidebarItem(rawValue: sidebar), !ids.contains(id) {
                sidebar = SidebarItem.project(ids.first ?? "").rawValue
            }
        }
    }

    private func takeRequest() {
        guard !request.isEmpty else { return }
        sidebar = request
        request = ""
    }

    private func sidebarList(_ items: [WorkItem]) -> some View {
        let now = items.filter { $0.tier == .now }
        return List(selection: selection) {
            entry(.needsMe, "Needs me", "tray.full", count: now.count)
            Section("Projects") {
                if plans.plans.isEmpty {
                    entry(.project(""), "Add a plan", "plus.circle", count: 0)
                }
                ForEach(plans.plans) { plan in
                    let broken = plans.errors[(plan.id as NSString).lastPathComponent] != nil
                    entry(.project(plan.id), plan.title,
                          broken ? "exclamationmark.triangle.fill" : "point.3.connected.trianglepath.dotted",
                          count: now.filter { $0.plan?.id == plan.id }.count)
                }
            }
            Section("Solo work") {
                entry(.soloPRs, "PRs and tasks", "arrow.triangle.pull", count: soloPRs(items).count)
                entry(.soloBranches, "Branches without a PR", "arrow.triangle.branch", count: branches(items).count)
            }
            Section("Reviews") {
                entry(.reviewsRequested, "Requested from me", "eye", count: reviews(items, requested: true).count)
                entry(.reviewsOther, "Mentions and watched", "at", count: reviews(items, requested: false).count)
            }
            Section("Agents") {
                entry(.agents, "Control center", "sparkles", count: agents.sessions.filter { $0.state == .waiting }.count)
            }
            Section("History") {
                entry(.activity, "Activity", "clock.arrow.circlepath", count: 0)
            }
        }
        .listStyle(.sidebar)
    }

    private func entry(_ item: SidebarItem, _ title: String, _ symbol: String, count: Int) -> some View {
        Label(title, systemImage: symbol).badge(count).tag(item)
    }

    private func soloPRs(_ items: [WorkItem]) -> [PullRequest] {
        items.filter { $0.desk == .solo }.compactMap(\.pr)
    }

    private func branches(_ items: [WorkItem]) -> [LocalProject] {
        items.filter { $0.desk == .solo && $0.pr == nil }.compactMap(\.worktree)
    }

    private func reviews(_ items: [WorkItem], requested: Bool) -> [PullRequest] {
        items.filter { $0.desk == .review }.compactMap(\.pr).filter { $0.isReview == requested }
    }

    @ViewBuilder private func detail(_ items: [WorkItem]) -> some View {
        switch SidebarItem(rawValue: sidebar) ?? .needsMe {
        case .needsMe:
            NeedsMeView(items: items) { sidebar = $0.rawValue }
        case .project(let id):
            if let plan = plans.plans.first(where: { $0.id == id }) {
                PlansView(plan: plan, extra: items.filter { $0.plan?.id == id && $0.planItem == nil }.compactMap(\.pr))
            } else {
                NoPlansView()
            }
        case .soloPRs:
            prList(soloPRs(items), emptyLabel: "No PRs outside your plans")
                .navigationTitle("PRs and tasks")
        case .soloBranches:
            ProjectsView(withoutPR: branches(items))
                .navigationTitle("Branches without a PR")
        case .reviewsRequested:
            prList(reviews(items, requested: true), emptyLabel: "Nothing awaiting your review")
                .navigationTitle("Requested from me")
        case .reviewsOther:
            VStack(spacing: 0) {
                WatchedPRsForm()
                Divider()
                prList(reviews(items, requested: false), emptyLabel: "No mentions or watched PRs")
            }
            .navigationTitle("Mentions and watched")
        case .agents:
            AgentsView().navigationTitle("Control center")
        case .activity:
            ActivityView()
                .navigationTitle("Activity")
                .toolbar {
                    if !store.activity.isEmpty {
                        Button { store.clearActivity() } label: {
                            Label("Clear activity", systemImage: "trash")
                        }
                        .help("Clear the activity history")
                    }
                }
        }
    }

    /// Poll countdown + refresh, under the sidebar.
    private var footer: some View {
        HStack(spacing: 10) {
            countdown
            Spacer()
            Button {
                Task { await store.refresh() }
                Task { await projects.scan() }
                Task { await agents.scan() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh now")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ViewBuilder private func prList(_ prs: [PullRequest], emptyLabel: String) -> some View {
        if let error = store.lastError, store.pullRequests.isEmpty {
            ContentUnavailableView {
                Label("Can't load PRs", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            }
        } else if prs.isEmpty {
            ContentUnavailableView(emptyLabel, systemImage: "checkmark.circle",
                                   description: Text("Nothing to show here right now."))
        } else {
            // ScrollView + LazyVStack (not List) so expanding a row animates its height
            // smoothly — List doesn't animate variable row heights and flickers.
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(prs) { pr in
                        PRRow(pr: pr).padding(.horizontal, 12)
                        Divider()
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var countdown: some View {
        Group {
            if let until = store.rateLimitedUntil, until > .now {
                Label("rate-limited", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help("GitHub API rate limit reached — showing last data; resumes automatically at \(until.formatted(date: .omitted, time: .shortened)).")
            } else if store.isRefreshing {
                Text("refreshing…")
            } else if let next = store.nextPollDate {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let secs = max(0, Int(next.timeIntervalSince(ctx.date).rounded()))
                    Text(verbatim: "next in \(secs)s").monospacedDigit()
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .help("Time until the next automatic refresh")
    }
}

/// Individually-watched PRs: add one by URL or ref, or stop watching it.
struct WatchedPRsForm: View {
    @Environment(PRStore.self) private var store
    @State private var newPR = ""

    var body: some View {
        @Bindable var settings = store.settings

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Watch a specific PR").font(.subheadline).bold()
                HStack {
                    TextField("URL or owner/repo#123", text: $newPR)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(GitHubClient.normalizePR(newPR) == nil)
                }
                if settings.customPRs.isEmpty {
                    Text("Watched PRs appear in the list below.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(settings.customPRs, id: \.self) { pr in
                        HStack {
                            Image(systemName: "eye").foregroundStyle(.secondary).font(.caption)
                            Text(pr).font(.caption)
                            Spacer()
                            Button {
                                settings.customPRs.removeAll { $0 == pr }
                                Task { await store.refresh() }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Stop watching")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private func add() {
        guard let normalized = GitHubClient.normalizePR(newPR) else { return }
        if !store.settings.customPRs.contains(normalized) {
            store.settings.customPRs.append(normalized)
        }
        newPR = ""
        Task { await store.refresh() }
    }
}

/// The real Finder icon for a path (consistent folder representation everywhere).
struct FolderIcon: View {
    let path: String
    var size: CGFloat = 16
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable().frame(width: size, height: size)
    }
}

/// Feature branches with work and no open PR, then every other local project.
struct ProjectsView: View {
    let withoutPR: [LocalProject]
    @Environment(ProjectStore.self) private var projects
    @State private var showOthers = false

    var body: some View {
        let others = projects.visibleProjects.filter { p in !withoutPR.contains { $0.id == p.id } }
        Group {
            if projects.visibleProjects.isEmpty {
                ContentUnavailableView(
                    projects.isScanning ? "Scanning…" : "No projects found",
                    systemImage: "folder",
                    description: Text("Add folders to scan in Settings → Projects → Project folders.")
                )
            } else {
                List {
                    if withoutPR.isEmpty {
                        Text("Every feature branch with recent work has an open PR.").foregroundStyle(.secondary)
                    }
                    ForEach(withoutPR) { ProjectRow(project: $0) }
                    if !others.isEmpty {
                        DisclosureGroup("Other local projects (\(others.count))", isExpanded: $showOthers) {
                            ForEach(others) { ProjectRow(project: $0) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .task { await projects.scan() }
    }
}

struct ProjectRow: View {
    let project: LocalProject
    var reason: ReasonLine? = nil
    @Environment(PRStore.self) private var store
    @Environment(AgentStore.self) private var agents

    private var matchedPR: PullRequest? {
        store.pullRequests.first { $0.repo == project.repo && $0.headBranch == project.branch }
    }

    var body: some View {
        HStack(spacing: 10) {
            FolderIcon(path: project.path)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).fontWeight(.medium)
                    if let branch = project.branch {
                        Label(branch, systemImage: "arrow.triangle.branch")
                            .labelStyle(.titleAndIcon).font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.secondary.opacity(0.15), in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: project.repo ?? project.path)
                    if let last = project.lastCommit {
                        Text("· last commit \(last, style: .relative) ago")
                    }
                    if let reason { Text("·"); reason }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if project.changedFiles > 0 {
                badge("\(project.changedFiles) changed", "pencil.circle.fill", .orange)
                    .help("\(project.changedFiles) uncommitted file(s)")
            }
            if let session = agents.session(inFolder: project.path), session.state != .inactive {
                AgentStateBadge(session: session)
                    .help("Agent: \(session.displayTitle) — \(session.stateHelp)")
            }
            if matchedPR == nil, project.isActiveWithoutPR(now: Date()) {
                badge("no open PR", "arrow.triangle.pull", .purple)
                    .help("Feature branch with recent or uncommitted work and no open PR")
                Button {
                    Task {
                        await AgentHandoff.send(prompt: agentPrompt(for: project),
                                                session: agents.liveSession(inFolder: project.path),
                                                path: project.path, settings: store.settings)
                    }
                } label: {
                    Image(systemName: "paperplane")
                }
                .buttonStyle(.borderless)
                .help("Send to agent: \(agentPrompt(for: project))")
                .linkCursor()
            }
            if let pr = matchedPR {
                Button {
                    if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
                } label: {
                    Label(pr.ref, systemImage: "arrow.triangle.pull")
                        .labelStyle(.titleAndIcon).font(.caption).lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(.green)
                .help("Open PR: \(pr.title)")
                .linkCursor()
            }
            Button {
                TerminalLauncher.open(path: project.path, settings: store.settings)
            } label: {
                Image(systemName: "terminal")
            }
            .buttonStyle(.borderless)
            .help("Open in terminal")
            .linkCursor()
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Open in Terminal") { TerminalLauncher.open(path: project.path, settings: store.settings) }
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
            }
        }
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon).font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

struct ActivityView: View {
    @Environment(PRStore.self) private var store
    @Environment(AgentStore.self) private var agents

    var body: some View {
        VStack(spacing: 0) {
            ProgressStrip(progress: dailyProgress(activity: store.activity, prs: store.pullRequests,
                                                  agents: agents.sessions, now: Date()))
            Divider()
            if store.activity.isEmpty {
                ContentUnavailableView(
                    "No activity yet", systemImage: "clock.arrow.circlepath",
                    description: Text("CI results, reviews, merges, and merge-conflict changes on your PRs will show up here.")
                )
            } else {
                List(store.activity) { ActivityRow(event: $0) }
                    .listStyle(.inset)
            }
        }
    }
}

/// Today at a glance: what landed, the state of my open PRs, and the agents.
struct ProgressStrip: View {
    let progress: DailyProgress

    var body: some View {
        HStack(spacing: 14) {
            Text("Today").font(.headline)
            stat("arrow.triangle.merge", "\(progress.merged) merged", .purple, "My PRs merged today")
            if progress.closed > 0 { stat("xmark.square", "\(progress.closed) closed", .secondary, "My PRs closed unmerged today") }
            Divider().frame(height: 14)
            stat("arrow.triangle.pull", "\(progress.openMine) open", .secondary, "My open PRs")
            if progress.failingCI > 0 { stat("xmark.circle.fill", "\(progress.failingCI) red CI", .red, "My PRs with failing CI") }
            stat("eye", "\(progress.inReview) in review", .secondary, "My ready PRs not yet approved")
            stat("hand.thumbsup.fill", "\(progress.approved) approved", .green, "My approved PRs")
            if progress.agentsWorking + progress.agentsNeedYou > 0 {
                Divider().frame(height: 14)
                stat("gearshape.2.fill", "\(progress.agentsWorking) working", .blue, "Agents running")
                if progress.agentsNeedYou > 0 {
                    stat("hand.raised.fill", "\(progress.agentsNeedYou) need you", .orange, "Agents finished or possibly waiting for approval")
                }
            }
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func stat(_ symbol: String, _ text: String, _ color: Color, _ help: String) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(color).help(help)
    }
}

struct ActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        Button {
            if let url = URL(string: event.url) { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: event.kind.symbol)
                    .foregroundStyle(color).font(.system(size: 14)).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.kind.label).fontWeight(.medium)
                    Text(verbatim: "\(event.repo) \(event.ref ?? "#\(event.number)") · \(event.title)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(event.date, style: .relative).font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .linkCursor()
    }

    private var color: Color {
        switch event.kind {
        case .ciPassed, .approved: .green
        case .ciFailed: .red
        case .changesRequested, .conflict, .commentAwaitingReply: .orange
        case .reviewRequested, .closed: .secondary
        case .merged: .purple
        }
    }
}

struct PRRow: View {
    let pr: PullRequest
    var reason: ReasonLine? = nil
    var tag: String? = nil
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @State private var expanded = false

    private var subtitle: String {
        let base = "\(pr.repo) \(pr.ref)"
        return pr.author.isEmpty ? base : "\(base) · @\(pr.author)"
    }

    /// Why this PR is here — most-specific reason wins (skip "authored", my PRs need no badge).
    private var relationBadge: (text: String, color: Color)? {
        if pr.relations.contains(.reviewDirect) { return ("review: you", .blue) }
        if pr.relations.contains(.reviewTeam) { return ("review: team", .purple) }
        if pr.relations.contains(.mentioned) { return ("mentioned", .orange) }
        if pr.relations.contains(.watched) { return ("watching", .secondary) }
        return nil
    }

    private var canHandOff: Bool {
        agents.liveSession(for: pr) != nil || projects.project(for: pr) != nil
    }

    private func sendToAgent() {
        Task {
            await AgentHandoff.send(prompt: agentPrompt(for: pr), session: agents.liveSession(for: pr),
                                    path: projects.project(for: pr)?.path, settings: projects.settings)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                PRDetail(pr: pr)
                    .padding(.leading, 26).padding(.top, 6).padding(.bottom, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.vertical, 2)
        .clipped()   // reveal the detail downward from the header, no overshoot flicker
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.caption2).foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 10)
            StatusIcons(pr: pr)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pr.title).lineLimit(1)
                    if pr.isDraft {
                        Text("Draft").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.secondary.opacity(0.2), in: Capsule())
                            .help("This PR is a draft")
                    }
                    if let badge = relationBadge {
                        Text(badge.text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(badge.color.opacity(0.18), in: Capsule())
                            .foregroundStyle(badge.color)
                    }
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
                HStack(spacing: 4) {
                    if let tag { Text(tag).fontWeight(.semibold) }
                    Text(verbatim: subtitle)
                    if let reason { Text("·"); reason }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let session = agents.session(for: pr), session.state != .inactive {
                AgentStateBadge(session: session)
                    .help("Agent: \(session.displayTitle) — \(session.stateHelp)")
            }
            if pr.isMine, pr.needsAgent, canHandOff {
                Button(action: sendToAgent) {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderless).foregroundStyle(.orange)
                .help("Send to agent: \(agentPrompt(for: pr))")
                .linkCursor()
            }
            if let project = projects.project(for: pr) {
                Button {
                    TerminalLauncher.open(path: project.path, settings: projects.settings)
                } label: {
                    Label(project.name, systemImage: "terminal")
                        .labelStyle(.titleAndIcon).font(.caption).lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(.blue)
                .help("Open worktree in terminal: \(project.path)")
                .linkCursor()
                .contextMenu {
                    Button("Open in Terminal") { TerminalLauncher.open(path: project.path, settings: projects.settings) }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
                    }
                }
            }
            Button {
                if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
            } label: {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.borderless)
            .help("Open on \(pr.provider.label)")
            .linkCursor()
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() } }
    }
}

/// Expanded detail for a PR: reviewers, metadata, and local worktree + actions.
struct PRDetail: View {
    let pr: PullRequest
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            checks
            reviews
            metadata
            local
        }
        .font(.caption)
    }

    @ViewBuilder private var checks: some View {
        ForEach(pr.checks.filter { $0.state.isFailure }, id: \.self) { check in
            CheckLine(check: check, repo: pr.repo, ignored: pr.ignoredFailures.contains(check))
        }
        if !pr.checksComplete {
            line("ellipsis.circle", "Only the first 100 checks are shown; ignoring needs them all", .secondary)
        }
    }

    @ViewBuilder private var reviews: some View {
        let noReviews = pr.approvers.isEmpty && pr.changeRequesters.isEmpty
            && pr.pendingReviewers.isEmpty && pr.commentedReviewers.isEmpty
        if noReviews {
            line("person.2", "No reviews yet", .secondary)
        } else {
            if !pr.approvers.isEmpty { line("checkmark.seal.fill", "Approved · " + names(pr.approvers), .green) }
            if !pr.changeRequesters.isEmpty { line("hand.raised.fill", "Changes · " + names(pr.changeRequesters), .orange) }
            if !pr.commentedReviewers.isEmpty { line("bubble.left.fill", "Commented · " + names(pr.commentedReviewers), .secondary) }
            if !pr.pendingReviewers.isEmpty { line("clock.fill", "Pending · " + names(pr.pendingReviewers), .secondary) }
        }
        if pr.unresolvedThreads > 0 {
            let awaiting = pr.awaitingMyReply
            line("bubble.left.and.bubble.right.fill",
                 "\(pr.unresolvedThreads) unresolved" + (awaiting > 0 ? " · \(awaiting) awaiting your reply" : ""),
                 awaiting > 0 ? .orange : .secondary)
        }
    }

    @ViewBuilder private var metadata: some View {
        if let base = pr.baseBranch {
            line("arrow.triangle.branch", "\(base) ← \(pr.headBranch ?? "?")" + diffStat, .secondary)
        }
        if !pr.labels.isEmpty {
            line("tag", pr.labels.joined(separator: ", "), .secondary)
        }
        if pr.updatedAt != nil || pr.comments != nil {
            line("clock.arrow.circlepath", metaFooter, .secondary)
        }
    }

    @ViewBuilder private var local: some View {
        if let project = projects.project(for: pr) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(.blue)
                Text(project.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button("Terminal") { TerminalLauncher.open(path: project.path, settings: projects.settings) }
                    .linkCursor()
                Button("Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path) }
                    .linkCursor()
                if pr.isMine {
                    Button("Send to agent") {
                        Task {
                            await AgentHandoff.send(prompt: agentPrompt(for: pr), session: agents.liveSession(for: pr),
                                                    path: project.path, settings: projects.settings)
                        }
                    }
                    .help(agentPrompt(for: pr))
                    .linkCursor()
                }
            }
            .buttonStyle(.link)
        }
    }

    private func line(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 14)
            Text(text).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func names(_ logins: [String]) -> String { logins.map { "@\($0)" }.joined(separator: ", ") }

    private var diffStat: String {
        guard let a = pr.additions, let d = pr.deletions else { return "" }
        return "  +\(a) −\(d)"
    }

    private var metaFooter: String {
        var parts: [String] = []
        if let updated = pr.updatedAt, let date = parseISODate(updated) {
            parts.append("updated \(relative(date))")
        }
        if let c = pr.comments, c > 0 { parts.append("\(c) comment\(c == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }
}

/// A failing check in the PR detail, with a toggle to ignore it repo-wide.
struct CheckLine: View {
    let check: CICheck
    let repo: String
    let ignored: Bool
    @Environment(PRStore.self) private var store

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ignored ? "eye.slash" : "xmark.octagon.fill")
                .foregroundStyle(ignored ? Color.secondary : Color.red).frame(width: 14)
            Text(check.name).fontWeight(ignored ? .regular : .medium)
                .foregroundStyle(ignored ? .tertiary : .secondary)
                .strikethrough(ignored)
            if ignored {
                Text("ignored").foregroundStyle(.tertiary)
            } else if let summary = check.summary, !summary.isEmpty {
                Text(summary).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
            }
            if let url = check.url.flatMap(URL.init(string:)) {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.square") }
                    .buttonStyle(.borderless).help("Open the check's details").linkCursor()
            }
            Button {
                store.setCheck(check.name, ignored: !ignored, in: repo)
            } label: {
                Image(systemName: ignored ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .help(ignored
                  ? "Stop ignoring “\(check.name)” in \(repo): its failures turn CI red again."
                  : "Ignore “\(check.name)” in \(repo): its failures won't turn CI red or send CI notifications on any PR there. Undo here or in Settings → Checks.")
            .linkCursor()
        }
        .help(check.summary ?? check.name)
    }
}

/// CI / review / mergeable status shown as SF Symbols, each with a hover tooltip.
struct StatusIcons: View {
    let pr: PullRequest

    // Fixed-width slots so CI / review / conflict icons line up in columns across rows.
    var body: some View {
        HStack(spacing: 4) {
            slot { icon(ciSymbol, ciColor).help(ciHelp) }
            slot {
                if let review = pr.reviewDecision {
                    icon(reviewSymbol(review), reviewColor(review)).help(reviewHelp(review))
                }
            }
            slot {
                if pr.mergeable == .conflicting {
                    icon("exclamationmark.triangle.fill", .orange)
                        .help("Merge conflict — this branch needs a rebase/merge before it can land")
                }
            }
        }
    }

    // A sized transparent base holds the column open even when the icon is absent.
    private func slot<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Color.clear.frame(width: 16, height: 16).overlay { content() }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).foregroundStyle(color).font(.system(size: 13))
    }

    private var ciSymbol: String {
        switch pr.ciState {
        case .success: "checkmark.circle.fill"
        case .failure, .error: "xmark.circle.fill"
        case .pending, .expected: "clock.fill"
        case nil: "circle.dashed"
        }
    }
    private var ciColor: Color {
        switch pr.ciState {
        case .success: .green
        case .failure, .error: .red
        case .pending, .expected: .yellow
        case nil: .secondary
        }
    }
    private var ciHelp: String {
        let base = switch pr.ciState {
        case .success: "CI checks passed"
        case .failure, .error: "CI checks failed"
        case .pending, .expected: "CI checks are still running"
        case nil: "No CI checks on this PR"
        }
        guard !pr.ignoredFailures.isEmpty else { return base }
        return base + " — ignoring failed " + pr.ignoredFailures.map(\.name).joined(separator: ", ")
    }

    private func reviewSymbol(_ d: ReviewDecision) -> String {
        switch d {
        case .approved: "hand.thumbsup.fill"
        case .changesRequested: "hand.raised.fill"
        case .reviewRequired: "eye.fill"
        }
    }
    private func reviewColor(_ d: ReviewDecision) -> Color {
        switch d {
        case .approved: .green
        case .changesRequested: .orange
        case .reviewRequired: .secondary
        }
    }
    private func reviewHelp(_ d: ReviewDecision) -> String {
        switch d {
        case .approved: "Review: approved"
        case .changesRequested: "Review: changes requested"
        case .reviewRequired: "Review: awaiting review (not yet reviewed)"
        }
    }
}
