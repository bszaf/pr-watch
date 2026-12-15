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

/// One piece of work: whatever subset exists of a plan row, a PR, a local branch and the agent
/// sessions on them.
struct WorkItem: Identifiable, Equatable, Sendable {
    let id: String
    var ticket: String?
    var plan: ProjectPlan?
    var planItem: PlanItem?
    var pr: PullRequest?
    var worktree: LocalProject?
    var agents: [AgentSession] = []
    var desk: Desk = .solo
    var tier: AttentionTier = .waiting
    var reasons: [String] = []

    var title: String {
        planItem?.row.title ?? pr?.title ?? worktree?.branch ?? agents.first?.displayTitle ?? id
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

/// The first ticket id in `title`, then in `branch`, whose team key is one of `keys`; an unknown
/// key is how `octocat/node-20` stays a branch name.
func ticketId(title: String?, branch: String?, keys: Set<String>) -> String? {
    [title, branch].compactMap { $0 }.flatMap(ticketsIn).first { keys.contains(teamKey($0)) }
}

// MARK: - Join

/// Work items from open PRs, plan items, local projects and agent sessions. A PR joins a plan row
/// by `owner/repo#n`, else by ticket when the row has no PR of its own; a project joins a PR by
/// repo + head branch, else a PR-less row by the ticket in its branch; a session joins every item
/// it works on. Merged rows have nothing left to do and are left out.
func workItems(prs: [PullRequest], plans: [(plan: ProjectPlan, items: [PlanItem])],
               worktrees: [LocalProject], sessions: [AgentSession], now: Date) -> [WorkItem] {
    let keys = ticketKeys(planTickets: plans.flatMap { $0.plan.file.prs.compactMap(\.ticket) }, titles: prs.map(\.title))
    var items: [WorkItem] = []
    var byRef: [String: Int] = [:]
    var byTicket: [String: Int] = [:]
    var planOfTicket: [String: ProjectPlan] = [:]
    for (plan, planItems) in plans {
        for row in plan.file.prs {
            if let t = row.ticket?.uppercased(), planOfTicket[t] == nil { planOfTicket[t] = plan }
        }
        for pi in planItems where pi.readiness != nil {
            let ticket = pi.row.ticket?.uppercased()
            if let ref = plan.ref(of: pi.row)?.lowercased(), byRef[ref] == nil { byRef[ref] = items.count }
            if let ticket, byTicket[ticket] == nil { byTicket[ticket] = items.count }
            items.append(WorkItem(id: "\(plan.id)#\(pi.id)", ticket: ticket, plan: plan, planItem: pi, pr: pi.pr))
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
    return items.map(classified)
}

// MARK: - Desk and tier

private func classified(_ item: WorkItem) -> WorkItem {
    var item = item
    let pr = item.pr
    item.desk = item.plan != nil ? .project : pr.map { !$0.isMine } == true ? .review : .solo

    var asks: [String] = []
    if let a = item.agents.first(where: { $0.state == .waiting }) {
        asks.append(a.exact ? "Agent needs you" + (a.waitingReason.map { ": \($0)" } ?? "") : "Agent may need you")
    }
    var problems: [String] = []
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
    } else if let ready = readyReason(item) {
        (item.tier, item.reasons) = (.ready, [ready] + finished)
    } else {
        (item.tier, item.reasons) = (.waiting, waitingReasons(item) + finished)
    }
    return item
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
