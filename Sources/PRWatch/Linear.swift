import Foundation

// MARK: - Model

/// A Linear issue, as `PRWatchIssue` in the queries below selects it.
struct LinearIssue: Equatable, Sendable, Decodable {
    struct State: Equatable, Sendable, Decodable {
        let name: String
        let type: String   // triage, backlog, unstarted, started, completed, canceled, duplicate
    }
    struct Ref: Equatable, Sendable, Decodable {
        let id: String
        let name: String
    }
    struct Team: Equatable, Sendable, Decodable {
        let key: String
    }

    let id: String
    let identifier: String
    let title: String
    let url: String
    let branchName: String
    let state: State
    let team: Team
    let project: Ref?
    let assignee: Ref?

    var isOpen: Bool { !["completed", "canceled", "duplicate"].contains(state.type) }
    var isStarted: Bool { state.type == "started" }
}

/// A workflow state of a team.
struct LinearState: Equatable, Sendable, Decodable {
    let id: String
    let name: String
    let type: String
    let position: Double
}

/// What the last Linear sync returned.
struct LinearData: Equatable, Sendable {
    var viewerId: String?
    var viewerName: String?
    var issues: [String: LinearIssue] = [:]   // by uppercased identifier
    var states: [String: [LinearState]] = [:] // by team key

    var teamKeys: Set<String> { Set(states.keys).union(issues.values.map(\.team.key)) }

    func issue(_ ticket: String?) -> LinearIssue? { ticket.flatMap { issues[$0.uppercased()] } }
    func isMine(_ issue: LinearIssue) -> Bool { viewerId != nil && issue.assignee?.id == viewerId }
}

/// A plan names its Linear project by id or by name (`linearProject`).
func linearPlan(of project: LinearIssue.Ref?, in plans: [ProjectPlan]) -> ProjectPlan? {
    guard let project else { return nil }
    return plans.first { p in
        p.file.linearProject.map { $0 == project.id || $0.caseInsensitiveCompare(project.name) == .orderedSame } ?? false
    }
}

// MARK: - State moves

enum TicketMove: Sendable, Equatable {
    case start, review, done

    var verb: String {
        switch self {
        case .start: "started"
        case .review: "in review"
        case .done: "done"
        }
    }
}

/// The state a move lands on: the team's first `started` or `completed` state by position; for
/// review, the first `started` state whose name says review (Linear has no review type).
func targetState(_ move: TicketMove, in states: [LinearState]) -> LinearState? {
    let sorted = states.sorted { $0.position < $1.position }
    switch move {
    case .start: return sorted.first { $0.type == "started" }
    case .review: return sorted.first { $0.type == "started" && $0.name.localizedCaseInsensitiveContains("review") }
    case .done: return sorted.first { $0.type == "completed" }
    }
}

/// True when `issue` sits before `target` in its team's workflow.
func isBefore(_ issue: LinearIssue, _ target: LinearState, in states: [LinearState]) -> Bool {
    let order = ["triage", "backlog", "unstarted"]
    if order.contains(issue.state.type) { return true }
    guard issue.state.type == "started", let current = states.first(where: { $0.name == issue.state.name }) else { return false }
    return current.position < target.position
}

// MARK: - Start from ticket

/// One line, like `agentPrompt(for:)`.
func ticketPrompt(_ issue: LinearIssue) -> String {
    "Linear ticket \(issue.identifier) “\(issue.title)” (\(issue.url)): read it, implement it on branch \(issue.branchName), commit, push and open a PR."
        .replacingOccurrences(of: "\n", with: " ")
}

/// `template` with each placeholder shell-quoted, then the agent command for the ticket.
func ticketStartCommand(template: String, repoPath: String, issue: LinearIssue, agentCommand: String) -> String {
    let values = ["repo": repoPath, "branch": issue.branchName, "ticket": issue.identifier, "title": issue.title, "url": issue.url]
    // One pass, so a value that spells a placeholder stays as written.
    let re = try! NSRegularExpression(pattern: #"\{(repo|branch|ticket|title|url)\}"#)
    var line = template.trimmingCharacters(in: .whitespaces)
    for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
        let r = Range(m.range, in: line)!, name = String(line[Range(m.range(at: 1), in: line)!])
        line.replaceSubrange(r, with: shellQuote(values[name]!))
    }
    let agent = agentCommandLine(template: agentCommand, prompt: ticketPrompt(issue))
    return line.isEmpty ? agent : "\(line) && \(agent)"
}

// MARK: - Notifications

/// Issues assigned to me now that weren't last time; none on first sight (`previous` nil).
func newlyAssigned(_ current: [LinearIssue], previous: Set<String>?) -> [LinearIssue] {
    guard let previous else { return [] }
    return current.filter { !previous.contains($0.identifier) }
}

/// Out of sync cases not listed last time; none on first sight (`previous` nil).
func newSyncIssues(_ current: [SyncIssue], previous: Set<String>?) -> [SyncIssue] {
    guard let previous else { return [] }
    return current.filter { !previous.contains($0.id) }
}

// MARK: - API

enum LinearError: LocalizedError, Equatable {
    case http(Int, String)
    case graphql(String)
    case rateLimited(Date?)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case let .http(code, message): "Linear HTTP \(code)" + (message.isEmpty ? "" : ": \(message.prefix(160))")
        case let .graphql(message): "Linear: \(message.prefix(200))"
        case let .rateLimited(until):
            "Linear rate limit reached" + (until.map { " — resumes at \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
        case let .transport(message): "Network error: \(message)"
        }
    }
}

struct LinearNodes<T: Decodable>: Decodable { let nodes: [T] }

struct LinearEnvelope<T: Decodable>: Decodable {
    struct Failure: Decodable {
        struct Extensions: Decodable { let code: String? }
        let message: String
        let extensions: Extensions?
    }
    let data: T?
    let errors: [Failure]?
}

/// The response of `LinearClient.mineQuery`.
struct LinearMine: Decodable {
    struct Viewer: Decodable {
        let id: String
        let name: String
        let assignedIssues: LinearNodes<LinearIssue>
    }
    struct Team: Decodable {
        let key: String
        let states: LinearNodes<LinearState>
    }
    let viewer: Viewer
    let teams: LinearNodes<Team>
    let projectIssues: LinearNodes<LinearIssue>?
}

struct LinearLookup: Decodable { let issues: LinearNodes<LinearIssue> }

/// `data` of a Linear response, or the error it carries. `RATELIMITED` comes with HTTP 429 and a
/// `Retry-After` in seconds.
func decodeLinear<T: Decodable>(_ type: T.Type, data: Data, status: Int, retryAfter: String?, now: Date = Date()) throws -> T {
    let envelope = try? JSONDecoder().decode(LinearEnvelope<T>.self, from: data)
    let limited = status == 429 || envelope?.errors?.contains { $0.extensions?.code == "RATELIMITED" } == true
    if limited { throw LinearError.rateLimited(retryAfter.flatMap(Double.init).map { now.addingTimeInterval($0) }) }
    if let data = envelope?.data, status == 200 { return data }
    let message = envelope?.errors?.map(\.message).joined(separator: "; ") ?? ""
    if status != 200 { throw LinearError.http(status, message) }
    throw LinearError.graphql(message.isEmpty ? "no data" : message)
}

/// The mine query's result as `LinearData`, with the project issues merged in.
func linearData(_ mine: LinearMine) -> LinearData {
    var data = LinearData(viewerId: mine.viewer.id, viewerName: mine.viewer.name)
    for issue in mine.viewer.assignedIssues.nodes + (mine.projectIssues?.nodes ?? []) {
        data.issues[issue.identifier.uppercased()] = issue
    }
    for team in mine.teams.nodes { data.states[team.key] = team.states.nodes }
    return data
}

/// An `IssueFilter` matching `ids` (`RVR-12`): per team key, the issue numbers.
func lookupFilter(_ ids: [String]) -> [String: Any] {
    var numbers: [String: [Int]] = [:]
    var order: [String] = []
    for id in ids {
        let parts = id.uppercased().split(separator: "-")
        guard parts.count == 2, let n = Int(parts[1]) else { continue }
        let key = String(parts[0])
        if numbers[key] == nil { order.append(key) }
        numbers[key, default: []].append(n)
    }
    return ["or": order.map { ["team": ["key": ["eq": $0]], "number": ["in": numbers[$0]!]] }]
}

/// A plan's `linearProject`: a UUID is the project's id, anything else its name.
func projectFilter(_ names: [String]) -> [String: Any] {
    let uuid = #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
    let match: [[String: Any]] = names.map { name in
        name.range(of: uuid, options: .regularExpression) != nil
            ? ["project": ["id": ["eq": name]]]
            : ["project": ["name": ["eqIgnoreCase": name]]]
    }
    return ["and": [LinearClient.openFilter, ["or": match]]]
}

/// Linear's GraphQL API with a personal key. Field names follow the published schema
/// (github.com/linear/linear, packages/sdk/src/schema.graphql).
struct LinearClient {
    let key: String
    static let endpoint = URL(string: "https://api.linear.app/graphql")!
    static let keychainAccount = "linear-api-key"
    static let openFilter: [String: Any] = ["state": ["type": ["nin": ["completed", "canceled", "duplicate"]]]]

    private static let fragment = """
    fragment PRWatchIssue on Issue { id identifier title url branchName state { name type } team { key } project { id name } assignee { id name } }
    """

    /// The `X-RateLimit-Requests-*` headers of a response.
    struct Budget: Equatable { let remaining: Int?; let reset: Date? }

    func viewerName() async throws -> String {
        struct R: Decodable { struct V: Decodable { let name: String }; let viewer: V }
        return try await post(R.self, "query PRWatchViewer { viewer { name } }", variables: [:]).0.viewer.name
    }

    /// Request (a): me, my open issues, the teams' workflow states, and the open issues of the
    /// plans' Linear projects.
    func mine(projects: [String], teamKeys: Set<String>) async throws -> (LinearData, Budget) {
        let projectField = projects.isEmpty ? "" : "projectIssues: issues(filter: $projects, first: 100) { nodes { ...PRWatchIssue } }"
        let query = """
        query PRWatchMine($open: IssueFilter!, $teams: TeamFilter\(projects.isEmpty ? "" : ", $projects: IssueFilter!") {
          viewer { id name assignedIssues(filter: $open, first: 100) { nodes { ...PRWatchIssue } } }
          teams(filter: $teams, first: 50) { nodes { key states(first: 25) { nodes { id name type position } } } }
          \(projectField)
        }
        \(Self.fragment)
        """
        var variables: [String: Any] = ["open": Self.openFilter,
                                        "teams": teamKeys.isEmpty ? NSNull() : ["key": ["in": teamKeys.sorted()]]]
        if !projects.isEmpty { variables["projects"] = projectFilter(projects) }
        let (mine, budget) = try await post(LinearMine.self, query, variables: variables)
        return (linearData(mine), budget)
    }

    /// Request (b): the issues behind ticket ids seen in plans, PRs and branches.
    func lookup(_ ids: [String]) async throws -> ([LinearIssue], Budget) {
        let query = "query PRWatchLookup($ids: IssueFilter!) { issues(filter: $ids, first: 100) { nodes { ...PRWatchIssue } } }\n" + Self.fragment
        let (found, budget) = try await post(LinearLookup.self, query, variables: ["ids": lookupFilter(ids)])
        return (found.issues.nodes, budget)
    }

    func move(issue: String, to state: String) async throws {
        struct R: Decodable { struct P: Decodable { let success: Bool }; let issueUpdate: P }
        let query = "mutation PRWatchMove($id: String!, $state: String!) { issueUpdate(id: $id, input: { stateId: $state }) { success } }"
        let result = try await post(R.self, query, variables: ["id": issue, "state": state]).0
        if !result.issueUpdate.success { throw LinearError.graphql("the state change was not applied") }
    }

    private func post<T: Decodable>(_ type: T.Type, _ query: String, variables: [String: Any]) async throws -> (T, Budget) {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        // Personal keys go bare; "Bearer" is for OAuth tokens.
        request.setValue(key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LinearError.transport(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        let remaining = http?.value(forHTTPHeaderField: "X-RateLimit-Requests-Remaining").flatMap(Int.init)
        let reset = http?.value(forHTTPHeaderField: "X-RateLimit-Requests-Reset").flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0 / 1000) }
        let value = try decodeLinear(T.self, data: data, status: http?.statusCode ?? 0,
                                     retryAfter: http?.value(forHTTPHeaderField: "Retry-After"))
        return (value, Budget(remaining: remaining, reset: reset))
    }
}
