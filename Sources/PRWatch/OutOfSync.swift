import Foundation

/// The five links of a work item, in strip order.
enum LinkKind: Int, CaseIterable, Sendable, Identifiable {
    case ticket, plan, pr, worktree, agent

    var id: Int { rawValue }
    var letter: String {
        switch self {
        case .ticket: "T"
        case .plan: "P"
        case .pr: "PR"
        case .worktree: "W"
        case .agent: "A"
        }
    }
    var name: String {
        switch self {
        case .ticket: "Ticket"
        case .plan: "Plan row"
        case .pr: "PR"
        case .worktree: "Worktree"
        case .agent: "Agent"
        }
    }
}

enum LinkMark: Sendable, Equatable { case present, missing, disagree }

/// One mark per `LinkKind`; a link another source disagrees with is `disagree` even when present.
func linkMarks(_ item: WorkItem, disagree: Set<LinkKind>) -> [LinkMark] {
    LinkKind.allCases.map { kind in
        if disagree.contains(kind) { return .disagree }
        let present = switch kind {
        case .ticket: item.ticket != nil || item.prTicket != nil
        case .plan: item.planItem != nil
        case .pr: item.pr != nil || item.planItem?.row.pr != nil
        case .worktree: item.worktree != nil
        case .agent: !item.agents.isEmpty
        }
        return present ? .present : .missing
    }
}

// MARK: - Out of sync

/// The reconciliation cases: those names, the plan files and local git can tell, then those that
/// need Linear's word.
enum SyncKind: String, CaseIterable, Sendable {
    case noTicket, rowWithoutTicket, ticketMismatch, otherPlan, duplicateTicket, branchWithoutPR
    case mergedTicketOpen, ticketClosed, startedNoBranch, notInPlan, ticketBehind

    var title: String {
        switch self {
        case .noTicket: "PR without a ticket"
        case .rowWithoutTicket: "Plan row without ticket or PR"
        case .ticketMismatch: "Ticket differs from the plan row"
        case .otherPlan: "Ticket of another plan"
        case .duplicateTicket: "Two PRs for one ticket"
        case .branchWithoutPR: "Branch without a PR"
        case .mergedTicketOpen: "PR merged, ticket still open"
        case .ticketClosed: "Ticket closed, work still open"
        case .startedNoBranch: "Ticket started, no branch"
        case .notInPlan: "In the Linear project, not in the plan"
        case .ticketBehind: "PR in review, ticket behind"
        }
    }
}

/// A one-click fix. Plan writes name the plan by its file path; `pr` in `addToPlan` is a
/// `PullRequest.id`.
enum SyncAction: Equatable, Sendable {
    case setTicket(plan: String, row: String, ticket: String)
    case askTicket(plan: String, row: String)
    case linkPR(plan: String, row: String, pr: Int)
    case addToPlan(plan: String, pr: String, ticket: String?)
    case openPR(repo: String, branch: String, base: String)
    case copyRename(String)
    case addTicketToPlan(plan: String, ticket: String)
    case moveTicket(issue: String, state: String)
    case startTicket(String)
    case openURL(String)

    /// Writes the plan file.
    var writesPlan: Bool {
        switch self {
        case .setTicket, .askTicket, .linkPR, .addToPlan, .addTicketToPlan: true
        case .openPR, .copyRename, .moveTicket, .startTicket, .openURL: false
        }
    }

    /// Changes something outside the app: Linear, or local git and an agent. Off in demo mode.
    var writesElsewhere: Bool {
        switch self {
        case .moveTicket, .startTicket: true
        default: false
        }
    }
}

struct SyncStep: Equatable, Sendable {
    let label: String
    let action: SyncAction
}

struct SyncIssue: Identifiable, Equatable, Sendable {
    let kind: SyncKind
    let subject: String           // with `kind`, what an ignore is remembered by
    let items: [String]           // work item ids; the first is the one to show
    let disagree: Set<LinkKind>
    let detail: String
    let steps: [SyncStep]

    var id: String { "\(kind.rawValue)|\(subject)" }
}

/// Out of sync cases over the work items. A repo uses tickets when a plan targets it or one of my
/// PRs there carries a ticket id (owner decision: no setting).
func syncIssues(items: [WorkItem], plans: [ProjectPlan], linear: LinearData = LinearData(), now: Date = Date()) -> [SyncIssue] {
    var out: [SyncIssue] = []
    var rowOfTicket: [String: (plan: ProjectPlan, row: PlanRow)] = [:]
    for plan in plans {
        for row in plan.file.prs {
            if let t = row.ticket?.uppercased(), rowOfTicket[t] == nil { rowOfTicket[t] = (plan, row) }
        }
    }
    let planRepos = { (p: ProjectPlan) in Set(([p.file.repo] + p.file.prs.map(p.repo(of:))).compactMap { $0?.lowercased() }) }
    let ticketRepos = plans.reduce(into: Set<String>()) { $0.formUnion(planRepos($1)) }
        .union(items.compactMap { i in i.pr.flatMap { $0.isMine && i.prTicket != nil ? $0.repo.lowercased() : nil } })

    for item in items {
        guard let pr = item.pr, pr.isMine, item.planItem == nil, item.ticket == nil,
              ticketRepos.contains(pr.repo.lowercased()) else { continue }
        let targets = pr.provider == .github ? plans.filter { planRepos($0).contains(pr.repo.lowercased()) } : []
        out.append(SyncIssue(
            kind: .noTicket, subject: pr.id, items: [item.id], disagree: [.ticket],
            detail: "\(pr.repo) uses tickets; neither the title nor the branch of \(pr.ref) names one",
            steps: targets.map { SyncStep(label: "Add \(pr.ref) to \($0.title)", action: .addToPlan(plan: $0.id, pr: pr.id, ticket: nil)) }))
    }

    for plan in plans {
        for row in plan.file.prs where row.ticket == nil && row.pr == nil && row.planStatus != .todo {
            out.append(SyncIssue(
                kind: .rowWithoutTicket, subject: "\(plan.id)#\(row.id)", items: ["\(plan.id)#\(row.id)"], disagree: [.ticket],
                detail: "Row \(row.displayLabel) of \(plan.title) is \(row.planStatus.label.lowercased()) with no ticket and no PR",
                steps: [SyncStep(label: "Set row \(row.displayLabel)'s ticket…", action: .askTicket(plan: plan.id, row: row.id))]))
        }
    }

    for item in items {
        guard let plan = item.plan, let pi = item.planItem, let pr = item.pr, let prTicket = item.prTicket else { continue }
        let rowTicket = pi.row.ticket?.uppercased()
        guard rowTicket != prTicket else { continue }
        let label = pi.row.displayLabel
        var steps = [SyncStep(label: "Set row \(label)'s ticket to \(prTicket)",
                              action: .setTicket(plan: plan.id, row: pi.id, ticket: prTicket))]
        if let rowTicket, pr.provider == .github, let command = renameCommand(pr, from: prTicket, to: rowTicket) {
            steps.append(SyncStep(label: "Copy rename command", action: .copyRename(command)))
        }
        if let other = rowOfTicket[prTicket], other.plan.id != plan.id {
            out.append(SyncIssue(
                kind: .otherPlan, subject: item.id, items: [item.id], disagree: [.ticket, .plan],
                detail: "\(pr.ref) carries \(prTicket) of \(other.plan.title) (row \(other.row.displayLabel)) but is row \(label) of \(plan.title)",
                steps: steps))
        } else {
            out.append(SyncIssue(
                kind: .ticketMismatch, subject: item.id, items: [item.id], disagree: [.ticket, .plan],
                detail: rowTicket.map { "Row \(label) says \($0); \(pr.ref) says \(prTicket)" }
                    ?? "Row \(label) has no ticket; \(pr.ref) says \(prTicket)",
                steps: steps))
        }
    }

    var byTicket: [String: [WorkItem]] = [:]
    var order: [String] = []
    for item in items where item.pr != nil {
        guard let t = item.prTicket ?? item.planItem?.row.ticket?.uppercased() else { continue }
        if byTicket[t] == nil { order.append(t) }
        byTicket[t, default: []].append(item)
    }
    for t in order {
        let group = byTicket[t]!
        guard group.count > 1 else { continue }
        let tracked = rowOfTicket[t]
        var steps: [SyncStep] = []
        if let (plan, row) = tracked.map({ ($0.plan, $0.row) }) {
            for pr in group.compactMap(\.pr) where pr.provider == .github && pr.number != row.pr
                && pr.repo.lowercased() == plan.repo(of: row)?.lowercased() {
                steps.append(SyncStep(label: "Set row \(row.displayLabel)'s PR to \(pr.ref)",
                                      action: .linkPR(plan: plan.id, row: row.id, pr: pr.number)))
                steps.append(SyncStep(label: "Add \(pr.ref) to \(plan.title) as its own row",
                                      action: .addToPlan(plan: plan.id, pr: pr.id, ticket: t)))
            }
        }
        let refs = group.compactMap(\.pr).map { "\($0.repo) \($0.ref)" }.joined(separator: " and ")
        out.append(SyncIssue(
            kind: .duplicateTicket, subject: t, items: group.map(\.id), disagree: [.pr],
            detail: "\(t) is on \(refs)" + (tracked?.row.pr.map { "; the plan row points at #\($0)" } ?? ""),
            steps: steps))
    }

    for item in items where item.pr == nil && item.planItem == nil && item.ticket == nil {
        guard let wt = item.worktree, let branch = wt.branch, let repo = wt.repo else { continue }
        out.append(SyncIssue(
            kind: .branchWithoutPR, subject: wt.path, items: [item.id], disagree: [.pr],
            detail: "\(branch) in \(wt.name) has " + (wt.changedFiles > 0 ? "\(wt.changedFiles) uncommitted files" : "recent commits") + " and no PR",
            steps: [SyncStep(label: "Open PR from branch", action: .openPR(repo: repo, branch: branch, base: wt.defaultBranch ?? "main"))]))
    }
    return out + linearIssues(items: items, plans: plans, linear: linear, now: now)
}

/// `move`'s step for `issue`, labelled with the team's real state name.
func moveStep(_ issue: LinearIssue, _ move: TicketMove, linear: LinearData) -> SyncStep? {
    guard let target = targetState(move, in: linear.states[issue.team.key] ?? []), target.name != issue.state.name else { return nil }
    return SyncStep(label: "Move \(issue.identifier) to \(target.name)", action: .moveTicket(issue: issue.id, state: target.id))
}

private func linearIssues(items: [WorkItem], plans: [ProjectPlan], linear: LinearData, now: Date) -> [SyncIssue] {
    var out: [SyncIssue] = []
    let onPRs = Set(items.compactMap { $0.pr != nil ? $0.prTicket : nil })
    for item in items {
        guard let issue = item.issue else { continue }
        let t = issue.identifier
        let open = SyncStep(label: "Open \(t) ↗", action: .openURL(issue.url))
        let state = issue.state.name

        if let m = item.merged, now.timeIntervalSince(m.date) >= mergeGrace {
            out.append(SyncIssue(
                kind: .mergedTicketOpen, subject: t, items: [item.id], disagree: [.ticket],
                detail: "GitHub: \(item.planItem.map { "row \($0.row.displayLabel)'s PR" } ?? "“\(m.title)”") merged · Linear: \(t) \(state)",
                steps: [moveStep(issue, .done, linear: linear), open].compactMap { $0 }))
        }

        let rowActive = item.planItem.map { $0.readiness != nil } ?? false
        if !issue.isOpen, item.pr != nil || rowActive {
            let work = item.pr.map { "\($0.repo) \($0.ref) is open" }
                ?? item.planItem.map { "row \($0.row.displayLabel) is \($0.status.label.lowercased())" } ?? ""
            var steps = [open]
            if let pr = item.pr { steps.append(SyncStep(label: "Open \(pr.ref) ↗", action: .openURL(pr.url))) }
            out.append(SyncIssue(kind: .ticketClosed, subject: t, items: [item.id], disagree: [.ticket],
                                 detail: "Linear: \(t) \(state) · \(work)", steps: steps))
        }

        if item.assignedToMe, issue.isStarted, item.pr == nil, item.worktree == nil, item.merged == nil,
           item.planItem?.row.pr == nil, !onPRs.contains(t) {
            out.append(SyncIssue(
                kind: .startedNoBranch, subject: t, items: [item.id], disagree: [.worktree],
                detail: "Linear: \(t) \(state), assigned to you · no branch, worktree or PR carries it",
                steps: [SyncStep(label: "Start: worktree + agent", action: .startTicket(t)), open]))
        }

        if let plan = item.plan, item.planItem == nil, issue.isOpen, item.pr?.isMine ?? true,
           linearPlan(of: issue.project, in: plans)?.id == plan.id,
           !plan.file.prs.contains(where: { $0.ticket?.uppercased() == t.uppercased() }) {
            let add = item.pr.map { SyncAction.addToPlan(plan: plan.id, pr: $0.id, ticket: t) }
                ?? .addTicketToPlan(plan: plan.id, ticket: t)
            out.append(SyncIssue(
                kind: .notInPlan, subject: t, items: [item.id], disagree: [.plan],
                detail: "Linear: \(t) \(state), project \(issue.project?.name ?? plan.title) · Plan: no row" + (item.pr.map { " · GitHub: \($0.ref)" } ?? ""),
                steps: [SyncStep(label: "Add \(t) to \(plan.title)", action: add)]))
        }

        if let pr = item.pr, pr.isMine, !pr.isDraft, issue.isOpen, item.merged == nil,
           let target = targetState(.review, in: linear.states[issue.team.key] ?? []),
           isBefore(issue, target, in: linear.states[issue.team.key] ?? []), let move = moveStep(issue, .review, linear: linear) {
            out.append(SyncIssue(
                kind: .ticketBehind, subject: t, items: [item.id], disagree: [.ticket],
                detail: "GitHub: \(pr.ref) ready for review · Linear: \(t) \(state)",
                steps: [move]))
        }
    }
    return out
}

/// Issues to list, and the ones dismissed by their `id`.
func partitionIgnored(_ issues: [SyncIssue], ignored: Set<String>) -> (shown: [SyncIssue], ignored: [SyncIssue]) {
    (issues.filter { !ignored.contains($0.id) }, issues.filter { ignored.contains($0.id) })
}

/// Links each work item's sources disagree on, from the listed issues.
func disagreements(_ issues: [SyncIssue]) -> [String: Set<LinkKind>] {
    var out: [String: Set<LinkKind>] = [:]
    for issue in issues {
        for id in issue.items { out[id, default: []].formUnion(issue.disagree) }
    }
    return out
}

/// `gh pr edit` with the title's `from` ticket replaced by `to`; nil when the id is only in the branch.
func renameCommand(_ pr: PullRequest, from: String, to: String) -> String? {
    guard let range = pr.title.range(of: from, options: .caseInsensitive) else { return nil }
    let title = pr.title.replacingCharacters(in: range, with: to)
    return "gh pr edit \(pr.number) -R \(pr.repo) --title \(shellQuote(title))"
}

/// Where a provider opens a new PR from `branch`; GitLab when `gitlabHost` is given.
func newPRURL(repo: String, branch: String, base: String, gitlabHost: String?) -> URL? {
    guard let host = gitlabHost else {
        return URL(string: "https://github.com/\(repo)/compare/\(base)...\(branch)?expand=1")
    }
    var c = URLComponents(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/\(repo)/-/merge_requests/new")
    c?.queryItems = [URLQueryItem(name: "merge_request[source_branch]", value: branch),
                     URLQueryItem(name: "merge_request[target_branch]", value: base)]
    return c?.url
}
