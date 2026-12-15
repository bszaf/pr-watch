import Foundation

/// Plan status of one row; the same values the PR map board uses.
enum PlanStatus: String, CaseIterable, Sendable {
    case todo = "TODO", draft = "DRAFT", waitingForReview = "WAITING_FOR_REVIEW", review = "REVIEW", done = "DONE"

    var label: String {
        switch self {
        case .todo: "To do"
        case .draft: "Draft"
        case .waitingForReview: "Waiting for your review"
        case .review: "In review"
        case .done: "Merged"
        }
    }
}

struct PlanLane: Codable, Equatable, Sendable {
    let id: String
    let name: String
}

/// One planned or open PR. Field names match the board's `prs/<id>` documents.
struct PlanRow: Codable, Equatable, Sendable, Identifiable {
    let id: String
    var label: String?
    var title: String?
    var lane: String?
    var order: Double?
    var deps: [String]?
    var soft: [String]?
    var pr: Int?
    var repo: String?
    var ticket: String?
    var status: String?
    var note: String?
    var scope: String?
    var size: String?
    var next: Bool?

    var planStatus: PlanStatus { status.flatMap(PlanStatus.init(rawValue:)) ?? .todo }
    var displayLabel: String { label ?? id }
}

/// `~/.claude/pr-maps/<name>.plan.json`: the board's `meta/board` fields plus its rows.
struct PlanFile: Codable, Equatable, Sendable {
    var version: Int?
    var title: String?
    var summary: String?
    var repo: String?                 // default repo of rows without their own
    var boardUrl: String?
    var linearWorkspace: String?
    var linearProject: String?        // Linear project id or name; its open issues are fetched
    var branchPattern: String?        // regex on head branches of PRs that belong to the plan
    var requiredApprovals: Int?
    var updatedAt: String?
    var lanes: [PlanLane]?
    var blocked: [String]?
    var defaults: [String]?
    var prs: [PlanRow]
}

/// A loaded plan file.
struct ProjectPlan: Identifiable, Equatable, Sendable {
    let id: String          // file path
    let file: PlanFile

    /// `business-application.plan.json` → `business-application`.
    var slug: String {
        let name = (id as NSString).lastPathComponent
        return name.hasSuffix(".plan.json") ? String(name.dropLast(10)) : name
    }
    var title: String { file.title ?? slug }
    var livePath: String { ((id as NSString).deletingLastPathComponent as NSString).appendingPathComponent(slug + ".live.json") }

    func repo(of row: PlanRow) -> String? { row.repo ?? file.repo }

    /// `owner/repo#n` of every row with a PR.
    func ref(of row: PlanRow) -> String? {
        guard let n = row.pr, let repo = repo(of: row) else { return nil }
        return "\(repo)#\(n)"
    }

    func linearURL(_ row: PlanRow) -> URL? {
        guard let ws = file.linearWorkspace, let t = row.ticket,
              t.range(of: #"^[A-Z][A-Z0-9]*-\d+$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://linear.app/\(ws)/issue/\(t)")
    }
}

/// GitHub's word on a planned PR.
enum PlanLive: Equatable, Sendable {
    case open(PullRequest)
    case merged
    case closed
}

enum Readiness: Equatable, Sendable {
    case merge                 // deps merged, approved, CI green
    case met                   // deps merged, PR open
    case start                 // deps merged, no PR yet
    case blocked([String])     // row ids of unmerged deps

    var key: String {
        switch self {
        case .merge: "merge"
        case .met: "met"
        case .start: "start"
        case .blocked: "blocked"
        }
    }
}

/// A row with GitHub's state folded in.
struct PlanItem: Identifiable, Equatable, Sendable {
    let row: PlanRow
    let status: PlanStatus
    let pr: PullRequest?        // open PR, when GitHub has it
    let readiness: Readiness?   // nil once merged
    var closed = false          // closed on GitHub without merging
    var id: String { row.id }
    var approved: Bool { pr?.reviewDecision == .approved }
}

/// The board's rule: merged → Merged, ready → In review, a draft stays Draft unless the plan
/// says Waiting for your review; without live data (or closed) the plan's status stands.
func resolvedStatus(_ planned: PlanStatus, live: PlanLive?) -> PlanStatus {
    switch live {
    case .merged: .done
    case .open(let pr) where !pr.isDraft: .review
    case .open: planned == .waitingForReview ? .waitingForReview : .draft
    case .closed, nil: planned
    }
}

func resolvePlan(_ plan: ProjectPlan, live: (PlanRow) -> PlanLive?) -> [PlanItem] {
    let rows = plan.file.prs
    var status: [String: PlanStatus] = [:]
    var lives: [String: PlanLive] = [:]
    for row in rows {
        let l = live(row)
        lives[row.id] = l
        status[row.id] = resolvedStatus(row.planStatus, live: l)
    }
    return rows.map { row in
        let s = status[row.id] ?? .todo
        var pr: PullRequest?
        if case .open(let p) = lives[row.id] { pr = p }
        var readiness: Readiness?
        if s != .done {
            let waits = (row.deps ?? []).filter { status[$0].map { $0 != .done } ?? false }
            if !waits.isEmpty { readiness = .blocked(waits) }
            else if row.pr == nil { readiness = .start }
            else { readiness = pr?.reviewDecision == .approved && pr?.ciState == .success ? .merge : .met }
        }
        return PlanItem(row: row, status: s, pr: pr, readiness: readiness, closed: lives[row.id] == .closed)
    }
}

// MARK: - Graph layout

struct PlanLayout: Equatable {
    struct Lane: Equatable { let id: String; let name: String; let y: Double; let height: Double }
    var positions: [String: CGPoint] = [:]   // top-left of each card
    var lanes: [Lane] = []
    var size: CGSize = .zero

    static let cardWidth = 232.0, cardHeight = 104.0, colGap = 48.0, rowGap = 10.0, lanePad = 12.0, left = 128.0
}

/// Lanes are rows (the plan's lane order, then any others as met), dependency depth is columns;
/// cards sharing a lane and depth stack in `order`.
func layoutPlan(_ plan: ProjectPlan) -> PlanLayout {
    typealias L = PlanLayout
    let rows = plan.file.prs
    let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var depth: [String: Int] = [:]
    func visit(_ row: PlanRow, _ path: Set<String>) -> Int {
        if let d = depth[row.id] { return d }
        if path.contains(row.id) { return 0 }   // a cycle in the file
        let ds = ((row.deps ?? []) + (row.soft ?? [])).compactMap { byId[$0] }
        let d = ds.map { visit($0, path.union([row.id])) + 1 }.max() ?? 0
        depth[row.id] = d
        return d
    }
    rows.forEach { _ = visit($0, []) }

    var laneOrder = (plan.file.lanes ?? []).map(\.id)
    for row in rows where !laneOrder.contains(row.lane ?? "") { laneOrder.append(row.lane ?? "") }
    let names = Dictionary((plan.file.lanes ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

    var layout = L()
    var y = 0.0
    for lane in laneOrder {
        let items = rows.filter { ($0.lane ?? "") == lane }.sorted { ($0.order ?? 0) < ($1.order ?? 0) }
        guard !items.isEmpty else { continue }
        var cells: [Int: Int] = [:]
        for row in items {
            let d = depth[row.id] ?? 0, n = cells[d, default: 0]
            cells[d] = n + 1
            layout.positions[row.id] = CGPoint(x: L.left + Double(d) * (L.cardWidth + L.colGap),
                                               y: y + L.lanePad + Double(n) * (L.cardHeight + L.rowGap))
        }
        let stack = Double(cells.values.max() ?? 1)
        let h = L.lanePad * 2 + stack * L.cardHeight + (stack - 1) * L.rowGap
        layout.lanes.append(.init(id: lane, name: names[lane] ?? (lane.isEmpty ? "Other" : lane), y: y, height: h))
        y += h
    }
    let cols = Double((depth.values.max() ?? 0) + 1)
    layout.size = CGSize(width: L.left + cols * (L.cardWidth + L.colGap), height: y)
    return layout
}

/// `id`, everything it needs (hard deps, transitively) and everything waiting on it.
func relatedRows(_ id: String, in rows: [PlanRow]) -> Set<String> {
    let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var out: Set<String> = [id]
    var up = [id]
    while let i = up.popLast() {
        for d in byId[i]?.deps ?? [] where out.insert(d).inserted { up.append(d) }
    }
    var down = [id], seenDown: Set<String> = [id]
    while let i = down.popLast() {
        for r in rows where (r.deps ?? []).contains(i) && seenDown.insert(r.id).inserted {
            out.insert(r.id); down.append(r.id)
        }
    }
    return out
}

// MARK: - New PRs join the plan

/// Rows for my open PRs that belong to the plan but aren't in it: the head branch matches the
/// plan's `branchPattern`, or names a ticket the plan already tracks (`…/rvr-123-…`). They
/// land in the lane of a row with the same ticket, else in a "new" lane.
func newPlanRows(_ plan: ProjectPlan, mine: [PullRequest]) -> [PlanRow] {
    let rows = plan.file.prs
    let known = Set(rows.compactMap { plan.ref(of: $0)?.lowercased() })
    let repos = Set(rows.compactMap { plan.repo(of: $0)?.lowercased() })
    let tickets = Set(rows.compactMap { $0.ticket?.uppercased() })
    let pattern = plan.file.branchPattern.flatMap { try? NSRegularExpression(pattern: $0) }
    var out: [PlanRow] = []
    for pr in mine where pr.provider == .github && repos.contains(pr.repo.lowercased())
        && !known.contains("\(pr.repo)#\(pr.number)".lowercased()) {
        guard let branch = pr.headBranch else { continue }
        let branchTickets = ticketsIn(branch)
        let ticket = branchTickets.first { tickets.contains($0) }
        let byPattern = pattern.map { $0.firstMatch(in: branch, range: NSRange(branch.startIndex..., in: branch)) != nil } ?? false
        guard ticket != nil || byPattern else { continue }
        out.append(planRow(for: pr, ticket: ticket ?? branchTickets.first, in: plan, after: out))
    }
    return out
}

/// A row for `pr` in `plan`: in the lane of a row with `ticket`, else in a "new" lane, after that
/// lane's last row (`added` counts rows not yet in the file).
func planRow(for pr: PullRequest, ticket: String?, in plan: ProjectPlan, after added: [PlanRow] = []) -> PlanRow {
    let rows = plan.file.prs
    let lane = ticket.flatMap { t in rows.first { $0.ticket?.uppercased() == t }?.lane } ?? "new"
    let order = (rows + added).filter { $0.lane == lane }.compactMap(\.order).max().map { $0 + 1 } ?? 0
    return PlanRow(
        id: "pr-\(pr.number)", label: "#\(pr.number)", title: pr.title, lane: lane, order: order,
        deps: [], pr: pr.number, repo: pr.repo == plan.file.repo ? nil : pr.repo,
        ticket: ticket, status: (pr.isDraft ? PlanStatus.draft : .review).rawValue,
        note: "added by PR Watch from \(pr.headBranch ?? pr.ref); set its lane and deps")
}

/// A row for a Linear ticket that has no PR yet, in the "new" lane.
func planRow(for issue: LinearIssue, in plan: ProjectPlan) -> PlanRow {
    let order = plan.file.prs.filter { $0.lane == "new" }.compactMap(\.order).max().map { $0 + 1 } ?? 0
    return PlanRow(
        id: issue.identifier.lowercased(), title: issue.title, lane: "new", order: order, deps: [],
        ticket: issue.identifier, status: PlanStatus.todo.rawValue,
        note: "added by PR Watch from Linear; set its lane and deps")
}

/// `bszaf/rvr-28056-photo-id` → ["RVR-28056"].
func ticketsIn(_ branch: String) -> [String] {
    let re = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*-\d+)(?!\d)"#)
    return re.matches(in: branch, range: NSRange(branch.startIndex..., in: branch)).compactMap {
        Range($0.range(at: 1), in: branch).map { branch[$0].uppercased() }
    }
}

/// Appends `rows` to the plan file's `prs`, leaving every other field as written.
func appendRows(_ rows: [PlanRow], toPlanAt path: String) throws {
    let url = URL(fileURLWithPath: path)
    guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { return }
    var prs = json["prs"] as? [Any] ?? []
    for row in rows {
        prs.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)))
    }
    json["prs"] = prs
    try writePlan(json, to: url)
}

/// Sets `fields` on row `id` of the plan file, leaving every other field and row as written;
/// false when no row has that id.
@discardableResult
func updateRow(_ id: String, inPlanAt path: String, set fields: [String: Any]) throws -> Bool {
    let url = URL(fileURLWithPath: path)
    guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
          var prs = json["prs"] as? [[String: Any]],
          let i = prs.firstIndex(where: { $0["id"] as? String == id }) else { return false }
    prs[i].merge(fields) { _, new in new }
    json["prs"] = prs
    try writePlan(json, to: url)
    return true
}

private func writePlan(_ json: [String: Any], to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: url, options: .atomic)
}

// MARK: - live.json for the board

/// One PR in the board's `live/prs` document.
struct BoardLive: Codable, Equatable, Sendable {
    let state: String
    let draft: Bool
    let ci: String
    let review: String
    let approvedBy: [String]
    let changesBy: [String]
    let waiting: [String]
}

struct BoardLiveFile: Codable, Equatable {
    let updatedAt: String
    let prs: [String: BoardLive]
}

/// Board live state keyed by PR number, for the rows GitHub reported on.
func boardLive(_ plan: ProjectPlan, live: (PlanRow) -> PlanLive?) -> [String: BoardLive] {
    var out: [String: BoardLive] = [:]
    for row in plan.file.prs {
        guard let n = row.pr, let l = live(row) else { continue }
        switch l {
        case .merged, .closed:
            out[String(n)] = BoardLive(state: l == .merged ? "MERGED" : "CLOSED", draft: false, ci: "none",
                                       review: "", approvedBy: [], changesBy: [], waiting: [])
        case .open(let pr):
            let ci = switch pr.ciState {
            case .failure, .error: "red"
            case .pending, .expected: "pending"
            case .success: "green"
            case nil: "none"
            }
            out[String(n)] = BoardLive(state: "OPEN", draft: pr.isDraft, ci: ci,
                                       review: pr.reviewDecision?.rawValue ?? "",
                                       approvedBy: pr.approvers, changesBy: pr.changeRequesters,
                                       waiting: pr.pendingReviewers)
        }
    }
    return out
}

// MARK: - Notifications

/// Banners for rows whose readiness moved forward: unblocked, or ready to merge.
func planNotifications(_ plan: ProjectPlan, items: [PlanItem], previous: [String: String]) -> [PendingNotification] {
    let labels = Dictionary(items.map { ($0.id, $0.row.displayLabel) }, uniquingKeysWith: { a, _ in a })
    return items.compactMap { item in
        guard let r = item.readiness, let old = previous[item.id], old != r.key else { return nil }
        let name = "\(item.row.displayLabel) \(item.row.title ?? "")".trimmingCharacters(in: .whitespaces)
        switch (old, r) {
        case ("blocked", .met), ("blocked", .start), ("blocked", .merge):
            let deps = (item.row.deps ?? []).compactMap { labels[$0] }.joined(separator: ", ")
            return PendingNotification(title: "🔓 Unblocked — \(name)",
                                       body: [plan.title, deps.isEmpty ? nil : "\(deps) merged"].compactMap { $0 }.joined(separator: " · "))
        case (_, .merge) where old != "merge":
            return PendingNotification(title: "🚀 Ready to merge — \(name)", body: "\(plan.title) · approved, CI green")
        default:
            return nil
        }
    }
}
