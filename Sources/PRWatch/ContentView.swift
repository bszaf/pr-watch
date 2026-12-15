import SwiftUI

/// A sidebar entry. `rawValue` is what `@SceneStorage` and the Go menu store.
enum SidebarItem: Hashable {
    case needsMe, outOfSync, project(String), soloPRs, soloTickets, soloBranches, reviewsRequested, reviewsOther, agents, activity

    init?(rawValue: String) {
        switch rawValue {
        case "needsMe": self = .needsMe
        case "outOfSync": self = .outOfSync
        case "soloPRs": self = .soloPRs
        case "soloTickets": self = .soloTickets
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
        case .outOfSync: "outOfSync"
        case .project(let id): "project:" + id
        case .soloPRs: "soloPRs"
        case .soloTickets: "soloTickets"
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
    @Environment(LinearStore.self) private var linear
    @Environment(\.openSettings) private var openSettings
    @SceneStorage("sidebar") private var sidebar = SidebarItem.needsMe.rawValue
    /// Set by the menu-bar dropdown to open the window on an entry.
    @AppStorage("sidebarRequest") private var request = ""
    @State private var work = WorkSelection()

    private var selection: Binding<SidebarItem?> {
        Binding(get: { SidebarItem(rawValue: sidebar) }, set: { if let item = $0 { sidebar = item.rawValue } })
    }

    var body: some View {
        let items = WorkBoard.items(store, plans, projects, agents, linear)
        let sync = WorkBoard.sync(items, plans, linear, ignored: store.settings.ignoredSync)
        let index = WorkIndex(byId: Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        NavigationSplitView {
            sidebarList(items, outOfSync: sync.shown.count)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) { Divider(); footer }
                }
        } detail: {
            // Empty states size to their content; without this the detail column collapses.
            detail(items, sync: sync, index: index).frame(maxWidth: .infinity, maxHeight: .infinity)
                .inspector(isPresented: $work.inspector) {
                    let item = work.id.flatMap { inspected($0, index) }
                    WorkInspector(item: item, issues: item.map { i in sync.shown.filter { $0.items.contains(i.id) } } ?? [])
                        .inspectorColumnWidth(min: 260, ideal: 320, max: 440)
                }
        }
        .environment(work)
        .environment(\.workIndex, index)
        .environment(\.syncDisagree, disagreements(sync.shown))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { work.inspector.toggle() } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help("Show or hide the inspector (⌥⌘I)")
            }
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

    /// A work item, or a merged plan row (`<plan path>#<row id>`), which isn't one.
    private func inspected(_ id: String, _ index: WorkIndex) -> WorkItem? {
        if let item = index.byId[id] { return item }
        guard let plan = plans.plans.first(where: { id.hasPrefix($0.id + "#") }) else { return nil }
        let row = String(id.dropFirst(plan.id.count + 1))
        return plans.items(plan).first { $0.id == row }.map { index.item(plan, $0) }
    }

    private func takeRequest() {
        guard !request.isEmpty else { return }
        sidebar = request
        request = ""
    }

    private func sidebarList(_ items: [WorkItem], outOfSync: Int) -> some View {
        let now = items.filter { $0.tier == .now }
        return List(selection: selection) {
            entry(.needsMe, "Needs me", "tray.full", count: now.count)
            entry(.outOfSync, "Out of sync", "arrow.triangle.2.circlepath", count: outOfSync)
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
                if linear.hasKey {
                    entry(.soloTickets, "Tickets", "ticket", count: tickets(items).count)
                }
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

    private func soloPRs(_ items: [WorkItem]) -> [WorkItem] {
        items.filter { $0.desk == .solo && $0.pr != nil }
    }

    /// Linear tickets of mine outside every plan that nothing else carries yet.
    private func tickets(_ items: [WorkItem]) -> [WorkItem] {
        items.filter { $0.desk == .solo && $0.issue != nil && $0.pr == nil && $0.planItem == nil && $0.worktree == nil }
    }

    private func branches(_ items: [WorkItem]) -> [WorkItem] {
        items.filter { $0.desk == .solo && $0.pr == nil && $0.worktree != nil }
    }

    private func reviews(_ items: [WorkItem], requested: Bool) -> [WorkItem] {
        items.filter { $0.desk == .review && $0.pr?.isReview == requested }
    }

    @ViewBuilder private func detail(_ items: [WorkItem], sync: (shown: [SyncIssue], ignored: [SyncIssue]),
                                     index: WorkIndex) -> some View {
        switch SidebarItem(rawValue: sidebar) ?? .needsMe {
        case .needsMe:
            NeedsMeView(items: items) { sidebar = $0.rawValue }
        case .outOfSync:
            OutOfSyncView(shown: sync.shown, ignored: sync.ignored, items: index.byId)
        case .project(let id):
            if let plan = plans.plans.first(where: { $0.id == id }) {
                PlansView(plan: plan, extra: items.filter { $0.plan?.id == id && $0.planItem == nil && ($0.pr != nil || $0.issue != nil) })
            } else {
                NoPlansView()
            }
        case .soloPRs:
            prList(soloPRs(items), emptyLabel: "No PRs outside your plans")
                .navigationTitle("PRs and tasks")
        case .soloTickets:
            prList(tickets(items), emptyLabel: "No tickets of yours outside your plans")
                .navigationTitle("Tickets")
                .navigationSubtitle("Assigned to you in Linear, with no branch or PR yet")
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

    /// Poll countdown + refresh, under the sidebar, and Linear's sync age when a key is set.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                countdown
                Spacer()
                Button {
                    Task { await store.refresh() }
                    Task { await projects.scan() }
                    Task { await agents.scan() }
                    Task { await linear.refresh(manual: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(store.isRefreshing)
                .help("Refresh now")
            }
            if linear.hasKey { LinearSyncLine() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ViewBuilder private func prList(_ prs: [WorkItem], emptyLabel: String) -> some View {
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
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(prs) { item in
                        WorkRow(item: item).padding(.horizontal, 6)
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
    let withoutPR: [WorkItem]
    @Environment(ProjectStore.self) private var projects
    @State private var showOthers = false

    var body: some View {
        let others = projects.visibleProjects.filter { p in !withoutPR.contains { $0.worktree?.id == p.id } }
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
                    ForEach(withoutPR) { WorkRow(item: $0) }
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

/// A PR's failing checks, each with Ignore.
struct PRChecks: View {
    let pr: PullRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(pr.checks.filter { $0.state.isFailure }, id: \.self) { check in
                CheckLine(check: check, repo: pr.repo, ignored: pr.ignoredFailures.contains(check))
            }
            if !pr.checksComplete {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).frame(width: 14)
                    Text("Only the first 100 checks are shown; ignoring needs them all").foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption)
    }
}

/// A PR's reviewers, metadata, and local worktree + actions.
struct PRDetail: View {
    let pr: PullRequest
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            reviews
            metadata
            local
        }
        .font(.caption)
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

/// A failing check, with a toggle to ignore it repo-wide.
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
