import SwiftUI

struct ContentView: View {
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @Environment(\.openSettings) private var openSettings
    @State private var tab: Tab = .mine
    @State private var showFilters = false

    enum Tab: String, CaseIterable, Identifiable {
        case mine = "Mine"
        case review = "Review"
        case others = "Others"
        case agents = "Agents"
        case activity = "Activity"
        case projects = "Projects"
        case plans = "Plans"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Empty states size to their content; without this the footer floats mid-window.
                tabContent.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                footer
            }
            .navigationTitle("PR Watch")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 14) {
                        tabGroup([.mine, .review, .others])   // pull requests
                        tabGroup([.agents, .activity, .projects, .plans])   // views
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if tab == .activity && !store.activity.isEmpty {
                        Button { store.clearActivity() } label: {
                            Label("Clear activity", systemImage: "trash")
                        }
                        .help("Clear the activity history")
                    }
                    filterButton
                    Button { openSettings() } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .help("Settings")
                }
            }
        }
    }

    /// A segmented control over a subset of tabs. The two groups share `tab`, so selecting
    /// in one clears the other's highlight — visually grouping PR tabs apart from views.
    private func tabGroup(_ tabs: [Tab]) -> some View {
        Picker("View", selection: $tab) {
            ForEach(tabs) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    /// Bottom status bar: poll countdown + refresh, kept out of the titlebar.
    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            countdown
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
        .background(.bar)
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .mine:
            prList(store.pullRequests.filter { $0.isMine }, emptyLabel: "No PRs of yours")
        case .review:
            prList(store.pullRequests.filter { $0.isReview && !$0.isMine },
                   emptyLabel: "Nothing awaiting your review")
        case .others:
            // Mentioned / watched — the "someone pinged me" bucket, excluding mine & review.
            prList(store.pullRequests.filter { !$0.isMine && !$0.isReview },
                   emptyLabel: "No mentions or watched PRs")
        case .agents: AgentsView()
        case .activity: ActivityView()
        case .projects: ProjectsView()
        case .plans: PlansView()
        }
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
        .padding(.leading, 8)
        .help("Time until the next automatic refresh")
    }

    private var filterButton: some View {
        Button {
            showFilters.toggle()
        } label: {
            Label("Watched PRs", systemImage: hasFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("Watched PRs")
        .popover(isPresented: $showFilters, arrowEdge: .bottom) {
            FilterPopover().frame(width: 340)
        }
    }

    private var hasFilter: Bool {
        !store.settings.customPRs.isEmpty
    }
}

/// Repo scoping + individually-watched PRs, tucked into a toolbar popover.
struct FilterPopover: View {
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
                    Text("Watched PRs appear under “Others.”")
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
        .padding(14)
        // Re-fetch when the popover closes so filter edits always take effect.
        .onDisappear { Task { await store.refresh() } }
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

struct ProjectsView: View {
    @Environment(ProjectStore.self) private var projects

    // Honor the repository filter (Settings → Repositories); empty = all.
    private var shown: [LocalProject] {
        let filters = projects.settings.repoFilters
        guard !filters.isEmpty else { return projects.projects }
        return projects.projects.filter { $0.repo.map(filters.contains) ?? false }
    }

    var body: some View {
        Group {
            if shown.isEmpty {
                ContentUnavailableView(
                    projects.isScanning ? "Scanning…" : "No projects found",
                    systemImage: "folder",
                    description: Text("Add folders to scan in Settings → Projects → Project folders.")
                )
            } else {
                List(shown) { ProjectRow(project: $0) }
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

struct PRRow: View {
    let pr: PullRequest
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @State private var expanded = false

    private var subtitle: String {
        let base = "\(pr.repo) \(pr.ref)"
        return pr.author.isEmpty ? base : "\(base) · @\(pr.author)"
    }

    /// Why this PR is here — most-specific reason wins (skip "authored", it's the Mine tab).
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
                Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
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
