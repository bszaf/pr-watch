import SwiftUI

/// The work item the inspector shows, shared by every list and the map.
@MainActor
@Observable
final class WorkSelection {
    var id: String?
    var inspector = false
    /// A plan row the map scrolls to once it appears.
    var mapFocus: String?

    func show(_ id: String) {
        self.id = id
        inspector = true
    }
}

/// Every work item by id, for views that list plan rows.
struct WorkIndex {
    var byId: [String: WorkItem] = [:]

    /// Merged rows aren't work items; they get a bare one.
    func item(_ plan: ProjectPlan, _ pi: PlanItem) -> WorkItem {
        let id = "\(plan.id)#\(pi.id)"
        return byId[id] ?? WorkItem(id: id, ticket: pi.row.ticket?.uppercased(), plan: plan, planItem: pi, pr: pi.pr,
                                    desk: .project, reasons: [pi.status.label])
    }
}

private struct WorkIndexKey: EnvironmentKey {
    static let defaultValue = WorkIndex()
}

private struct SyncDisagreeKey: EnvironmentKey {
    static let defaultValue: [String: Set<LinkKind>] = [:]
}

extension EnvironmentValues {
    var workIndex: WorkIndex {
        get { self[WorkIndexKey.self] }
        set { self[WorkIndexKey.self] = newValue }
    }

    /// Per work item id, the links listed Out of sync issues disagree on.
    var syncDisagree: [String: Set<LinkKind>] {
        get { self[SyncDisagreeKey.self] }
        set { self[SyncDisagreeKey.self] = newValue }
    }
}

// MARK: - Link strip

/// Ticket, plan row, PR, worktree, agent: filled when present, dashed when missing, orange when
/// sources disagree.
struct LinkStripView: View {
    let item: WorkItem
    var compact = false
    var disagree: Set<LinkKind>? = nil   // instead of the listed issues'
    @Environment(\.syncDisagree) private var listed

    var body: some View {
        let marks = linkMarks(item, disagree: disagree ?? listed[item.id] ?? [])
        HStack(spacing: compact ? 2 : 3) {
            ForEach(LinkKind.allCases) { kind in
                square(kind, marks[kind.rawValue]).help(help(kind, marks[kind.rawValue]))
            }
        }
    }

    private func square(_ kind: LinkKind, _ mark: LinkMark) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 1.5 : 2.5)
        let fill: Color = switch mark {
        case .present: .secondary.opacity(0.5)
        case .missing: .clear
        case .disagree: .orange
        }
        return shape.fill(fill)
            .overlay {
                if mark == .missing {
                    shape.strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                }
            }
            .overlay {
                if !compact {
                    Text(kind.letter).font(.system(size: 7, weight: .bold))
                        .foregroundStyle(mark == .missing ? Color.secondary : .white)
                }
            }
            .frame(width: compact ? 8 : (kind == .pr ? 17 : 13), height: compact ? 8 : 13)
    }

    private func help(_ kind: LinkKind, _ mark: LinkMark) -> String {
        let value: String? = switch kind {
        case .ticket:
            [item.ticket, item.prTicket.flatMap { $0 == item.ticket ? nil : "PR says \($0)" }]
                .compactMap { $0 }.joined(separator: " · ").nilIfEmpty
        case .plan:
            item.planItem.map { "\($0.row.displayLabel) · \(item.plan?.title ?? "")" }
                ?? item.plan.map { "\($0.title), not one of its rows" }
        case .pr:
            item.pr.map { "\($0.repo) \($0.ref)" } ?? item.planItem?.row.pr.map { "#\($0)" }
        case .worktree:
            item.worktree.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        case .agent:
            item.agents.first.map { "\($0.stateLabel) — \($0.displayTitle)" }
        }
        let text = "\(kind.name): \(value ?? "none")"
        return mark == .disagree ? text + " — out of sync" : text
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Inspector

struct WorkInspector: View {
    let item: WorkItem?
    let issues: [SyncIssue]
    @Environment(PlanStore.self) private var plans
    @Environment(ProjectStore.self) private var projects
    @Environment(AgentStore.self) private var agents
    @Environment(WorkSelection.self) private var selection
    @AppStorage("sidebarRequest") private var sidebarRequest = ""
    @AppStorage("planMode") private var planMode = PlansView.Mode.next

    var body: some View {
        if let item {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(item)
                    section("Links") { links(item) }
                    if let issue = item.issue {
                        section("Ticket") { TicketSection(item: item, issue: issue) }
                    }
                    if !issues.isEmpty {
                        section("Out of sync") {
                            ForEach(issues) { issue in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(issue.detail).font(.caption)
                                    SyncSteps(issue: issue, ignored: false)
                                }
                            }
                        }
                    }
                    ForEach(item.agents) { session in
                        section("Agent") { agentBlock(session, item) }
                    }
                    if let pr = item.pr, pr.checks.contains(where: { $0.state.isFailure }) || !pr.checksComplete {
                        section("Failing checks") { PRChecks(pr: pr) }
                    }
                    if let pr = item.pr {
                        section("Pull request") { PRDetail(pr: pr) }
                    } else if let worktree = item.worktree {
                        section("Branch") { branch(worktree) }
                    }
                    if let row = item.planItem?.row, row.size != nil || row.scope != nil || row.note != nil {
                        section("Plan row") { rowFacts(row) }
                    }
                    if let plan = item.plan, let planItem = item.planItem {
                        section("Dependencies") { dependencies(plan, planItem) }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("Nothing selected", systemImage: "sidebar.trailing",
                                   description: Text("Select a row to see its links, agent, checks and dependencies."))
        }
    }

    private func header(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                LinkStripView(item: item)
                if !item.reasons.isEmpty {
                    ReasonLine(text: item.reason, tier: item.tier).font(.caption)
                }
            }
            if let pr = item.pr, pr.isReview, let plan = item.plan {
                let unblocks = item.planItem.map { pi in plans.items(plan).filter { ($0.row.deps ?? []).contains(pi.id) } } ?? []
                Label("In your project \(plan.title)"
                      + (unblocks.isEmpty ? "" : " · unblocks " + unblocks.map(\.row.displayLabel).joined(separator: ", ")),
                      systemImage: "star.fill")
                    .font(.caption).foregroundStyle(.blue)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: Links

    @ViewBuilder private func links(_ item: WorkItem) -> some View {
        let ticket = item.ticket ?? item.prTicket
        let state = item.issue.map { " · \($0.state.name)" } ?? ""
        link(.ticket, (ticket.map { t in (item.prTicket.map { $0 == t ? t : "\(t) · PR says \($0)" } ?? t) + state }),
             action: (item.issue.flatMap { URL(string: $0.url) } ?? ticket.flatMap(ticketURL)).map { url in { NSWorkspace.shared.open(url) } })
        if let plan = item.plan {
            link(.plan, planLine(plan, item), action: { showInMap(plan, item.planItem?.id) })
        } else {
            link(.plan, nil, action: nil)
        }
        link(.pr, prLine(item), action: prURL(item).map { url in { NSWorkspace.shared.open(url) } })
        if let worktree = item.worktree {
            HStack(spacing: 6) {
                link(.worktree, (worktree.path as NSString).abbreviatingWithTildeInPath,
                     action: { TerminalLauncher.open(path: worktree.path, settings: projects.settings) })
                Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).help("Reveal in Finder").linkCursor()
            }
        } else {
            link(.worktree, nil, action: nil)
        }
        let session = item.agents.first
        link(.agent, session.map { "\($0.stateLabel) · \($0.displayTitle)" },
             action: session.map { s in { Task { await TerminalLauncher.focusOrOpen(tty: s.tty, path: s.cwd, settings: agents.settings) } } })
    }

    private func link(_ kind: LinkKind, _ value: String?, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kind.name).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                Text(value ?? "none").foregroundStyle(value == nil ? .tertiary : .primary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if action != nil, value != nil { Image(systemName: "arrow.up.forward").imageScale(.small).foregroundStyle(.secondary) }
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil || value == nil)
        .linkCursor()
    }

    private func planLine(_ plan: ProjectPlan, _ item: WorkItem) -> String {
        guard let pi = item.planItem else { return "\(plan.title) · not one of its rows" }
        let lane = pi.row.lane.map { id in plan.file.lanes?.first { $0.id == id }?.name ?? id }
        let state = switch pi.readiness {
        case .merge?: "ready to merge"
        case .met?: "can go to master"
        case .start?: "can start"
        case .blocked?: "blocked"
        case nil: "merged"
        }
        return ([pi.row.displayLabel, lane, state].compactMap { $0 } + [plan.title]).joined(separator: " · ")
    }

    private func prLine(_ item: WorkItem) -> String? {
        if let pr = item.pr {
            let need = item.plan?.file.requiredApprovals
            let approvals = pr.reviewDecision == .approved ? "approved"
                : need.map { "\(pr.approvers.count) of \($0) approvals" } ?? "\(pr.approvers.count) approvals"
            return "\(pr.repo) \(pr.ref) · \(pr.isDraft ? "draft" : "open") · \(approvals)"
        }
        guard let n = item.planItem?.row.pr else { return nil }
        return "#\(n) · " + (item.planItem?.closed == true ? "closed" : item.planItem?.status == .done ? "merged" : "not fetched")
    }

    private func prURL(_ item: WorkItem) -> URL? {
        if let pr = item.pr { return URL(string: pr.url) }
        guard let plan = item.plan, let row = item.planItem?.row, let n = row.pr, let repo = plan.repo(of: row) else { return nil }
        return URL(string: "https://github.com/\(repo)/pull/\(n)")
    }

    /// Without Linear data, built from the workspace of a plan whose tickets share the team key.
    private func ticketURL(_ ticket: String) -> URL? {
        let key = ticket.prefix { $0 != "-" } + "-"
        let plan = plans.plans.first { p in
            p.file.linearWorkspace != nil && p.file.prs.contains { $0.ticket?.uppercased().hasPrefix(key) == true }
        }
        return plan?.linearURL(PlanRow(id: "", ticket: ticket))
    }

    private func showInMap(_ plan: ProjectPlan, _ row: String?) {
        if let row { selection.id = "\(plan.id)#\(row)" }
        selection.mapFocus = row
        planMode = .map
        sidebarRequest = SidebarItem.project(plan.id).rawValue
    }

    // MARK: Plan row

    private func rowFacts(_ row: PlanRow) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            if let size = row.size { fact("Size", size) }
            if let scope = row.scope { fact("Scope", scope) }
            if let note = row.note { fact("Now", note) }
        }
        .font(.caption).textSelection(.enabled)
    }

    private func fact(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dependencies(_ plan: ProjectPlan, _ item: PlanItem) -> some View {
        let items = plans.items(plan)
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let unblocks = items.filter { ($0.row.deps ?? []).contains(item.id) }.map(\.id)
        let groups = [("Needs", item.row.deps ?? []), ("Works end to end after", item.row.soft ?? []), ("Unblocks", unblocks)]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { title, ids in
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    ForEach(ids, id: \.self) { id in
                        Button { showInMap(plan, id) } label: {
                            HStack(spacing: 6) {
                                Circle().fill((byId[id]?.status ?? .todo).color).frame(width: 7, height: 7)
                                Text(byId[id].map { "\($0.row.displayLabel) \($0.row.title ?? "")" } ?? id).lineLimit(1)
                                Text(byId[id]?.status.label.lowercased() ?? "").foregroundStyle(.secondary)
                            }
                            .font(.caption).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Show in map").linkCursor()
                    }
                }
            }
            if groups.allSatisfy({ $0.1.isEmpty }) {
                Text("No dependencies either way").font(.caption).foregroundStyle(.secondary)
            }
            Button("Show in map") { showInMap(plan, item.id) }.buttonStyle(.link).font(.caption)
        }
    }

    // MARK: Agent and branch

    private func agentBlock(_ session: AgentSession, _ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AgentStateIcon(state: session.state, help: session.stateHelp)
                Text(session.displayTitle).fontWeight(.medium).lineLimit(2)
            }
            Text("\(session.stateLabel) · " + (session.exact ? "reported by the Claude Code hooks" : "guessed from the transcript"))
                .font(.caption).foregroundStyle(.secondary)
            if let reason = session.waitingReason {
                Text(reason).font(.caption)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack(spacing: 4) {
                Text(verbatim: [session.folder, session.branch].compactMap { $0 }.joined(separator: " · "))
                Text("·")
                Text(session.lastActivity, style: .relative)
            }
            .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            HStack(spacing: 12) {
                Button(session.tty == nil ? "Open terminal" : "Go to terminal") {
                    Task { await TerminalLauncher.focusOrOpen(tty: session.tty, path: session.cwd, settings: agents.settings) }
                }
                .help(session.terminalHelp)
                if let pr = item.pr, pr.isMine {
                    Button("Send to agent") {
                        Task {
                            await AgentHandoff.send(prompt: agentPrompt(for: pr), session: agents.liveSession(for: pr),
                                                    path: projects.project(for: pr)?.path, settings: agents.settings)
                        }
                    }
                    .help(agentPrompt(for: pr))
                }
            }
            .buttonStyle(.link).font(.caption)
        }
    }

    private func branch(_ worktree: LocalProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: [worktree.repo, worktree.branch].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if worktree.changedFiles > 0 { Text("\(worktree.changedFiles) uncommitted files ·") }
                if let last = worktree.lastCommit { Text("last commit \(last, style: .relative) ago") }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Terminal") { TerminalLauncher.open(path: worktree.path, settings: projects.settings) }
                Button("Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path) }
                Button("Send to agent") {
                    Task {
                        await AgentHandoff.send(prompt: agentPrompt(for: worktree), session: agents.liveSession(inFolder: worktree.path),
                                                path: worktree.path, settings: projects.settings)
                    }
                }
                .help(agentPrompt(for: worktree))
            }
            .buttonStyle(.link).font(.caption)
        }
    }
}

// MARK: - Out of sync

/// An issue's one-click fixes, then Ignore (or Un-ignore).
struct SyncSteps: View {
    let issue: SyncIssue
    let ignored: Bool
    @Environment(PRStore.self) private var store
    @Environment(PlanStore.self) private var plans
    @Environment(LinearStore.self) private var linear
    @Environment(\.workIndex) private var index
    @State private var asking = false
    @State private var ticket = ""

    var body: some View {
        HStack(spacing: 12) {
            if !ignored {
                ForEach(issue.steps, id: \.label) { step in
                    if case .askTicket(let plan, let row) = step.action {
                        Button(step.label) { asking = true }
                            .disabled(store.settings.demoMode)
                            .help(help(step))
                            .popover(isPresented: $asking, arrowEdge: .bottom) { askTicket(plan: plan, row: row) }
                    } else if case .startTicket(let t) = step.action, let ticket = linear.data.issue(t) {
                        StartTicketButton(issue: ticket, item: issue.items.first.flatMap { index.byId[$0] })
                    } else {
                        Button(step.label) { SyncRunner.run(step.action, store: store, plans: plans, linear: linear) }
                            .disabled((step.action.writesPlan || step.action.writesElsewhere) && store.settings.demoMode)
                            .help(help(step))
                    }
                }
            }
            Button(ignored ? "Un-ignore" : issue.kind == .noTicket ? "Not needed" : "Ignore") {
                var list = store.settings.ignoredSync
                if ignored { list.removeAll { $0 == issue.id } } else { list.append(issue.id) }
                store.settings.ignoredSync = list
            }
            .foregroundStyle(.secondary)
            .help(ignored ? "List it again" : "Hide this until you un-ignore it")
        }
        .buttonStyle(.link).font(.caption)
    }

    private func help(_ step: SyncStep) -> String {
        if case .moveTicket = step.action {
            return store.settings.demoMode ? "Demo mode doesn't write to Linear" : "Changes the ticket's state in Linear"
        }
        guard step.action.writesPlan else { return step.label }
        return store.settings.demoMode ? "Demo mode doesn't write plan files" : "Writes the plan file"
    }

    private func askTicket(plan: String, row: String) -> some View {
        let valid = ticket.range(of: #"^[A-Za-z][A-Za-z0-9]*-\d+$"#, options: .regularExpression) != nil
        return VStack(alignment: .leading, spacing: 8) {
            Text("Ticket for the row").font(.subheadline).bold()
            TextField("RVR-123", text: $ticket).textFieldStyle(.roundedBorder).frame(width: 180)
                .onSubmit { if valid { write(plan, row) } }
            Button("Write \(valid ? ticket.uppercased() : "it") to the plan") { write(plan, row) }.disabled(!valid)
        }
        .padding(12)
    }

    private func write(_ plan: String, _ row: String) {
        SyncRunner.run(.setTicket(plan: plan, row: row, ticket: ticket.uppercased()), store: store, plans: plans, linear: linear)
        asking = false
        ticket = ""
    }
}

@MainActor
enum SyncRunner {
    static func run(_ action: SyncAction, store: PRStore, plans: PlanStore, linear: LinearStore) {
        do {
            switch action {
            case .setTicket(let plan, let row, let ticket):
                try write(plan, row, ["ticket": ticket])
            case .linkPR(let plan, let row, let pr):
                try write(plan, row, ["pr": pr])
            case .addToPlan(let planId, let prId, let ticket):
                guard let plan = plans.plans.first(where: { $0.id == planId }),
                      let pr = store.pullRequests.first(where: { $0.id == prId }) else { return }
                try appendRows([planRow(for: pr, ticket: ticket, in: plan)], toPlanAt: plan.id)
            case .openPR(let repo, let branch, let base):
                let gitlab = store.pullRequests.contains { $0.provider == .gitlab && $0.repo.lowercased() == repo.lowercased() }
                if let url = newPRURL(repo: repo, branch: branch, base: base, gitlabHost: gitlab ? store.settings.gitlabHost : nil) {
                    NSWorkspace.shared.open(url)
                }
                return
            case .copyRename(let command):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                Notifier.notify(title: "Rename command copied", body: command)
                return
            case .addTicketToPlan(let planId, let ticket):
                guard let plan = plans.plans.first(where: { $0.id == planId }), let issue = linear.data.issue(ticket) else { return }
                try appendRows([planRow(for: issue, in: plan)], toPlanAt: plan.id)
            case .moveTicket(let issue, let state):
                Task { await linear.move(issue: issue, to: state) }
                return
            case .openURL(let url):
                if let url = URL(string: url) { NSWorkspace.shared.open(url) }
                return
            case .askTicket, .startTicket:
                return
            }
            plans.reload()
        } catch {
            Notifier.notify(title: "Couldn't write the plan", body: error.localizedDescription)
        }
    }

    private struct RowMissing: LocalizedError {
        let row: String
        var errorDescription: String? { "No row “\(row)” in the plan file." }
    }

    private static func write(_ plan: String, _ row: String, _ fields: [String: Any]) throws {
        guard try updateRow(row, inPlanAt: plan, set: fields) else { throw RowMissing(row: row) }
    }
}

struct OutOfSyncView: View {
    let shown: [SyncIssue]
    let ignored: [SyncIssue]
    let items: [String: WorkItem]
    @State private var showIgnored = false

    var body: some View {
        Group {
            if shown.isEmpty && ignored.isEmpty {
                ContentUnavailableView("Everything is in sync", systemImage: "checkmark.circle",
                                       description: Text("Plan rows, PRs, tickets and branches agree."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(SyncKind.allCases, id: \.self) { kind in
                            let list = shown.filter { $0.kind == kind }
                            if !list.isEmpty {
                                Text("\(kind.title) · \(list.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                                    .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 2)
                                rows(list, ignored: false)
                            }
                        }
                        if !ignored.isEmpty {
                            DisclosureGroup("Ignored (\(ignored.count))", isExpanded: $showIgnored) {
                                rows(ignored, ignored: true)
                            }
                            .padding(.horizontal, 12).padding(.top, 14)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .navigationTitle("Out of sync")
        .navigationSubtitle("\(shown.count) to reconcile")
    }

    private func rows(_ list: [SyncIssue], ignored: Bool) -> some View {
        ForEach(list) { issue in
            SyncIssueRow(issue: issue, item: issue.items.first.flatMap { items[$0] }, ignored: ignored)
                .padding(.horizontal, 12)
            Divider().padding(.leading, 12)
        }
    }
}

struct SyncIssueRow: View {
    let issue: SyncIssue
    let item: WorkItem?
    let ignored: Bool
    @Environment(WorkSelection.self) private var selection

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let item { LinkStripView(item: item, disagree: issue.disagree).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 3) {
                Text(item?.title ?? issue.subject).lineLimit(1)
                Text(issue.detail).font(.caption).foregroundStyle(.secondary)
                SyncSteps(issue: issue, ignored: ignored)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .background(item != nil && selection.id == item?.id ? Color.accentColor.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { if let id = item?.id { selection.show(id) } }
        .opacity(ignored ? 0.6 : 1)
    }
}
