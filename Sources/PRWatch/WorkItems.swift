import Foundation

/// The kind of work an item is: a row of one of my plans, my work outside any plan, or
/// someone else's PR.
enum Desk: Int, CaseIterable, Sendable, Identifiable {
    case project, solo, review

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .project: "Project"
        case .solo: "Solo"
        case .review: "Review"
        }
    }
}

/// How much an item needs me; Needs me lists the tiers in this order.
enum AttentionTier: Int, CaseIterable, Comparable, Sendable, Identifiable {
    case now, ready, agents, waiting

    static func < (l: AttentionTier, r: AttentionTier) -> Bool { l.rawValue < r.rawValue }
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .now: "Needs you now"
        case .ready: "Ready to move"
        case .agents: "Agents working"
        case .waiting: "Waiting on others"
        }
    }
}

/// A PR of mine that merged, from the activity feed.
struct MergedPR: Equatable, Sendable {
    let ref: String             // lowercased owner/repo#n
    let title: String
    let date: Date
}

/// One piece of work: whatever subset exists of a Linear ticket, a plan row, a PR, a local branch
/// and the agent sessions on them.
struct WorkItem: Identifiable, Equatable, Sendable {
    let id: String
    var ticket: String?
    var prTicket: String?        // the id the PR's own title or branch carries
    var issue: LinearIssue?      // Linear's ticket for `ticket ?? prTicket`
    var assignedToMe = false
    var merged: MergedPR?        // a merged PR of a ticket still open in Linear
    var plan: ProjectPlan?
    var planItem: PlanItem?
    var pr: PullRequest?
    var worktree: LocalProject?
    var agents: [AgentSession] = []
    var desk: Desk = .solo
    var tier: AttentionTier = .waiting
    var reasons: [String] = []

    var title: String {
        planItem?.row.title ?? pr?.title ?? issue?.title ?? worktree?.branch ?? agents.first?.displayTitle ?? id
    }
    var reason: String { reasons.joined(separator: " · ") }
    var agentWaiting: Bool { agents.contains { $0.state == .waiting } }
}

// MARK: - Tickets

private func teamKey(_ ticket: String) -> String { String(ticket.prefix { $0 != "-" }) }

/// Team keys (`RVR`) that ticket ids use: those of plan rows, and conventional-commit scopes in
/// PR titles (`feat(RVR-1): …`).
func ticketKeys(planTickets: [String], titles: [String]) -> Set<String> {
    let scope = try! NSRegularExpression(pattern: #"^\w+\(([A-Za-z][A-Za-z0-9]*)-\d+\)"#)
    var keys = Set(planTickets.flatMap(ticketsIn).map(teamKey))
    for title in titles {
        if let m = scope.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let r = Range(m.range(at: 1), in: title) {
            keys.insert(title[r].uppercased())
        }
    }
    return keys
}

/// `ticketKeys` plus the team keys Linear reported.
func knownTicketKeys(prs: [PullRequest], plans: [ProjectPlan], linear: LinearData) -> Set<String> {
    ticketKeys(planTickets: plans.flatMap { $0.file.prs.compactMap(\.ticket) }, titles: prs.map(\.title)).union(linear.teamKeys)
}

/// The first ticket id in `title`, then in `branch`, whose team key is one of `keys`; an unknown
/// key is how `octocat/node-20` stays a branch name.
func ticketId(title: String?, branch: String?, keys: Set<String>) -> String? {
    [title, branch].compactMap { $0 }.flatMap(ticketsIn).first { keys.contains(teamKey($0)) }
}

// MARK: - Join

/// Work items from open PRs, plan items, local projects, agent sessions and Linear tickets. A PR
/// joins a plan row by `owner/repo#n`, else by ticket when the row has no PR of its own; a project
/// joins a PR by repo + head branch, else a PR-less row by the ticket in its branch; a session
/// joins every item it works on. Merged rows have nothing left to do and are left out, unless
/// their ticket is still open in Linear. An open ticket assigned to me, or in a plan's Linear
/// project, that nothing else carries is an item of its own.
func workItems(prs: [PullRequest], plans: [(plan: ProjectPlan, items: [PlanItem])],
               worktrees: [LocalProject], sessions: [AgentSession], now: Date,
               linear: LinearData = LinearData(), merged: [MergedPR] = []) -> [WorkItem] {
    let keys = knownTicketKeys(prs: prs, plans: plans.map(\.plan), linear: linear)
    let mergedByRef = Dictionary(merged.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
    var items: [WorkItem] = []
    var byRef: [String: Int] = [:]
    var byTicket: [String: Int] = [:]
    var planOfTicket: [String: ProjectPlan] = [:]
    for (plan, planItems) in plans {
        for row in plan.file.prs {
            if let t = row.ticket?.uppercased(), planOfTicket[t] == nil { planOfTicket[t] = plan }
        }
        for pi in planItems {
            let ticket = pi.row.ticket?.uppercased()
            var mergedPR: MergedPR?
            if pi.readiness == nil {
                guard linear.issue(ticket)?.isOpen == true, let ref = plan.ref(of: pi.row)?.lowercased() else { continue }
                mergedPR = mergedByRef[ref] ?? MergedPR(ref: ref, title: pi.row.title ?? ref, date: .distantPast)
            }
            if let ref = plan.ref(of: pi.row)?.lowercased(), byRef[ref] == nil { byRef[ref] = items.count }
            if let ticket, byTicket[ticket] == nil { byTicket[ticket] = items.count }
            items.append(WorkItem(id: "\(plan.id)#\(pi.id)", ticket: ticket, merged: mergedPR, plan: plan, planItem: pi, pr: pi.pr))
        }
    }

    for pr in prs {
        if pr.provider == .github, let i = byRef["\(pr.repo)#\(pr.number)".lowercased()] {
            items[i].pr = pr
            continue
        }
        let ticket = ticketId(title: pr.title, branch: pr.headBranch, keys: keys)
        if let ticket, let i = byTicket[ticket], items[i].pr == nil, items[i].planItem?.row.pr == nil {
            items[i].pr = pr
            continue
        }
        items.append(WorkItem(id: pr.id, ticket: ticket, plan: ticket.flatMap { planOfTicket[$0] }, pr: pr))
    }

    for wt in worktrees {
        let onPR = items.indices.filter { i in
            items[i].pr.map { wt.branch != nil && $0.repo == wt.repo && $0.headBranch == wt.branch } ?? false
        }
        if !onPR.isEmpty {
            if let i = onPR.first(where: { items[$0].worktree == nil }) { items[i].worktree = wt }
            continue
        }
        guard wt.isActiveWithoutPR(now: now) else { continue }
        let ticket = ticketId(title: nil, branch: wt.branch, keys: keys)
        if let ticket, let i = byTicket[ticket], items[i].pr == nil, items[i].worktree == nil {
            items[i].worktree = wt
            continue
        }
        items.append(WorkItem(id: wt.id, ticket: ticket, worktree: wt))
    }

    var attached = Set<String>()
    for s in sessions where s.state != .inactive {
        for i in items.indices {
            let onPR = items[i].pr.map(s.works(on:)) ?? false
            let inFolder = items[i].worktree.map { s.cwd == $0.path || s.cwd.hasPrefix($0.path + "/") } ?? false
            if onPR || inFolder {
                items[i].agents.append(s)
                attached.insert(s.id)
            }
        }
    }
    // A finished session with nothing attached is history, not work; the control center lists it.
    for s in sessions where (s.state == .waiting || s.state == .working) && !attached.contains(s.id) {
        items.append(WorkItem(id: "agent:\(s.id)", agents: [s]))
    }
    for i in items.indices {
        items[i].prTicket = items[i].pr.flatMap { ticketId(title: $0.title, branch: $0.headBranch, keys: keys) }
    }
    joinLinear(&items, linear: linear, plans: plans.map(\.plan), worktrees: worktrees, merged: merged, keys: keys)
    return items.map { classified($0, now: now) }
}

/// Merges whose ticket Linear may still be catching up on; its own automation moves it.
let mergeGrace: TimeInterval = 600

private func joinLinear(_ items: inout [WorkItem], linear: LinearData, plans: [ProjectPlan], worktrees: [LocalProject],
                        merged: [MergedPR], keys: Set<String>) {
    guard !linear.issues.isEmpty else { return }
    var carried = Set<String>()
    for i in items.indices {
        guard let t = items[i].ticket ?? items[i].prTicket else { continue }
        carried.insert(t)
        if let issue = linear.issue(t) {
            items[i].issue = issue
            items[i].assignedToMe = linear.isMine(issue)
            // A review whose ticket is in my plan's project lists under that project.
            if items[i].plan == nil, let p = linearPlan(of: issue.project, in: plans) { items[i].plan = p }
        }
    }
    for wt in worktrees {
        if let t = wt.branch.flatMap({ ticketId(title: nil, branch: $0, keys: keys) }) { carried.insert(t) }
    }
    let mergedByTicket = Dictionary(merged.compactMap { m in ticketId(title: m.title, branch: nil, keys: keys).map { ($0, m) } },
                                    uniquingKeysWith: { a, _ in a })
    for (id, issue) in linear.issues.sorted(by: { $0.key < $1.key }) where issue.isOpen && !carried.contains(id) {
        let owner = linearPlan(of: issue.project, in: plans)
        let mine = linear.isMine(issue)
        guard mine || owner != nil else { continue }
        items.append(WorkItem(id: "linear:\(id)", ticket: id, issue: issue, assignedToMe: mine,
                              merged: mergedByTicket[id], plan: owner))
    }
}

// MARK: - Desk and tier

private func classified(_ item: WorkItem, now: Date) -> WorkItem {
    var item = item
    let pr = item.pr
    item.desk = item.plan != nil ? .project : pr.map { !$0.isMine } == true ? .review : .solo

    var asks: [String] = []
    if let a = item.agents.first(where: { $0.state == .waiting }) {
        asks.append(a.exact ? "Agent needs you" + (a.waitingReason.map { ": \($0)" } ?? "") : "Agent may need you")
    }
    var problems: [String] = []
    if let issue = item.issue, let m = item.merged, now.timeIntervalSince(m.date) >= mergeGrace {
        problems.append("PR merged, ticket still \(issue.state.name)")
    }
    if let issue = item.issue, !issue.isOpen, pr?.isMine ?? (item.planItem != nil) {
        problems.append("Ticket \(issue.state.name.lowercased())")
    }
    if let pr, !pr.isMine {
        if pr.relations.contains(.reviewDirect) { asks.append("Review requested") }
        else if pr.relations.contains(.reviewTeam) { asks.append("Review requested from your team") }
    } else if let pr {
        if pr.ciState?.isFailure == true { problems.append("CI failed") }
        if pr.mergeable == .conflicting { problems.append("Merge conflict") }
        if pr.reviewDecision == .changesRequested { problems.append("Changes requested") }
        if pr.awaitingMyReply > 0 {
            problems.append(pr.awaitingMyReply == 1 ? "1 thread awaits your reply" : "\(pr.awaitingMyReply) threads await your reply")
        }
    }
    let finished = item.agents.contains { $0.state == .idle } ? ["Agent finished"] : []

    if !asks.isEmpty {
        (item.tier, item.reasons) = (.now, asks + problems)
    } else if item.agents.contains(where: { $0.state == .working }) {
        (item.tier, item.reasons) = (.agents, ["Agent working"] + problems)
    } else if !problems.isEmpty {
        (item.tier, item.reasons) = (.now, problems + finished)
    } else if let ticketOnly = ticketReasons(item) {
        (item.tier, item.reasons) = ticketOnly
    } else if let ready = readyReason(item) {
        (item.tier, item.reasons) = (.ready, [ready] + finished)
    } else {
        (item.tier, item.reasons) = (.waiting, waitingReasons(item) + finished)
    }
    return item
}

/// A ticket nothing else carries: started and mine needs me, mine can start, else it waits.
private func ticketReasons(_ item: WorkItem) -> (AttentionTier, [String])? {
    guard let issue = item.issue, item.pr == nil, item.planItem == nil, item.worktree == nil, item.merged == nil else { return nil }
    let notInPlan = item.plan.map { "in \($0.title), not in its plan" }
    if item.assignedToMe && issue.isStarted {
        return (.now, ["Assigned to you · \(issue.state.name) · no branch yet"] + [notInPlan].compactMap { $0 })
    }
    if item.assignedToMe { return (.ready, ["Assigned to you · \(issue.state.name)"] + [notInPlan].compactMap { $0 }) }
    return (.waiting, [issue.state.name] + [notInPlan].compactMap { $0 })
}

private func readyReason(_ item: WorkItem) -> String? {
    switch item.planItem?.readiness {
    case .merge?: return "Ready to merge"
    case .met? where item.planItem?.closed == false: return "Can go to master"
    case .start? where item.pr == nil: return "Can start"
    default: break
    }
    if let pr = item.pr, pr.isMine, !pr.isDraft, pr.reviewDecision == .approved, pr.ciState == .success {
        return "Ready to merge"
    }
    if item.pr == nil, item.planItem == nil, item.worktree != nil { return "No PR yet" }
    return nil
}

private func waitingReasons(_ item: WorkItem) -> [String] {
    if case .blocked(let ids)? = item.planItem?.readiness, let plan = item.plan {
        let labels = ids.map { id in plan.file.prs.first { $0.id == id }?.displayLabel ?? id }
        return ["Waits on " + labels.joined(separator: ", ")]
    }
    if item.planItem?.closed == true { return ["PR closed"] }
    if item.merged != nil { return ["Merged"] }
    guard let pr = item.pr else { return [] }
    if !pr.isMine {
        if pr.relations.contains(.mentioned) { return ["Mentioned"] }
        if pr.relations.contains(.watched) { return ["Watching"] }
        return pr.author.isEmpty ? [] : ["By @\(pr.author)"]
    }
    if pr.ciState == .pending || pr.ciState == .expected { return ["CI running"] }
    if pr.isDraft { return ["Draft"] }
    return [pr.reviewDecision == .approved ? "Approved" : "In review"]
}

// MARK: - Order

struct TierGroup: Identifiable, Equatable {
    let tier: AttentionTier
    let items: [WorkItem]
    var id: AttentionTier { tier }
}

/// Needs me's order. Within a tier the desks take turns (project, solo, review) so the first
/// screen holds every kind of work; within a desk an agent waiting on me goes first, since it
/// burns time already paid for, and the join order holds otherwise.
func needsMeOrder(_ items: [WorkItem]) -> [TierGroup] {
    AttentionTier.allCases.compactMap { tier in
        let inTier = items.filter { $0.tier == tier }
        var queues = Desk.allCases.map { desk in
            let q = inTier.filter { $0.desk == desk }
            return q.filter(\.agentWaiting) + q.filter { !$0.agentWaiting }
        }
        var out: [WorkItem] = []
        while queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices where !queues[i].isEmpty { out.append(queues[i].removeFirst()) }
        }
        return out.isEmpty ? nil : TierGroup(tier: tier, items: out)
    }
}
