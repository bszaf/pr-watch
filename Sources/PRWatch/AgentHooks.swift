import Foundation
import HookKit

/// Installs PR Watch's `pr-watch-hook` helper into Claude Code's user settings. Only entries
/// whose command names the helper are ever added or removed; everything else is left alone.
enum HookInstaller {
    static var settingsPath: String { NSHomeDirectory() + "/.claude/settings.json" }
    static var helperPath: String { HookPaths.base.appendingPathComponent("bin/pr-watch-hook").path }
    static let marker = "pr-watch-hook"

    /// Context needs SessionStart and UserPromptSubmit to block for their output; the rest
    /// only record state and run in the background.
    static let events: [(name: String, async: Bool)] = [
        ("SessionStart", false), ("UserPromptSubmit", false), ("PostToolUse", true),
        ("PermissionRequest", true), ("Notification", true), ("Stop", true),
        ("StopFailure", true), ("SessionEnd", true),
    ]

    /// The helper inside the running app bundle; absent when not run from `PR Watch.app`.
    static var bundledHelper: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pr-watch-hook")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func isOurs(_ group: Any) -> Bool {
        ((group as? [String: Any])?["hooks"] as? [[String: Any]] ?? [])
            .contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    static func removing(_ settings: [String: Any]) -> [String: Any] {
        var out = settings
        guard var hooks = settings["hooks"] as? [String: Any] else { return out }
        for (event, groups) in hooks {
            guard let list = groups as? [Any] else { continue }
            let kept = list.filter { !isOurs($0) }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        out["hooks"] = hooks.isEmpty ? nil : hooks
        return out
    }

    static func installing(_ settings: [String: Any], command: String) -> [String: Any] {
        var out = removing(settings)
        var hooks = out["hooks"] as? [String: Any] ?? [:]
        for e in events {
            var hook: [String: Any] = ["type": "command", "command": command, "timeout": 5]
            if e.async { hook["async"] = true }
            hooks[e.name] = (hooks[e.name] as? [Any] ?? []) + [["hooks": [hook]]]
        }
        out["hooks"] = hooks
        return out
    }

    static func isInstalled(_ settings: [String: Any]) -> Bool {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return events.allSatisfy { e in (hooks[e.name] as? [Any] ?? []).contains(where: isOurs) }
    }

    static func isInstalled() -> Bool {
        (try? read()).map(isInstalled) ?? false
    }

    static func install() throws {
        guard let helper = bundledHelper else { throw InstallError.noHelper }
        try copyHelper(from: helper)
        let settings = try read()
        let backup = settingsPath + ".pr-watch-backup"
        if FileManager.default.fileExists(atPath: settingsPath), !FileManager.default.fileExists(atPath: backup) {
            try FileManager.default.copyItem(atPath: settingsPath, toPath: backup)
        }
        try write(installing(settings, command: shellQuote(helperPath)))
    }

    static func uninstall() throws {
        try write(removing(try read()))
    }

    /// Keeps the installed helper in step with the app after a rebuild or update.
    static func refreshHelper() {
        guard let helper = bundledHelper, isInstalled(),
              FileManager.default.contents(atPath: helper.path) != FileManager.default.contents(atPath: helperPath)
        else { return }
        try? copyHelper(from: helper)
    }

    private static func copyHelper(from helper: URL) throws {
        let fm = FileManager.default
        let dst = URL(fileURLWithPath: helperPath)
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dst.appendingPathExtension("new")
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: helper, to: tmp)
        _ = try fm.replaceItemAt(dst, withItemAt: tmp)
    }

    private static func read() throws -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: settingsPath) else { return [:] }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw InstallError.unreadable }
        return json
    }

    private static func write(_ settings: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(atPath: (settingsPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: settingsPath), options: .atomic)
    }

    enum InstallError: LocalizedError {
        case noHelper, unreadable
        var errorDescription: String? {
            switch self {
            case .noHelper: "The hook helper ships inside PR Watch.app; launch the app bundle built by build.sh."
            case .unreadable: "~/.claude/settings.json isn't a JSON object; fix it by hand first."
            }
        }
    }
}

// MARK: - Session state from hooks

/// Latest hook record per session id; files of sessions gone for two days are deleted.
func readHookRecords(base: URL = HookPaths.base, now: Date) -> [String: HookRecord] {
    let fm = FileManager.default
    var out: [String: HookRecord] = [:]
    for dir in [HookPaths.state(base), HookPaths.injected(base)] {
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? now
            if now.timeIntervalSince(modified) > 2 * 86400 { try? fm.removeItem(at: url); continue }
            guard dir == HookPaths.state(base), name.hasSuffix(".json"),
                  let r = try? JSONDecoder().decode(HookRecord.self, from: Data(contentsOf: url)) else { continue }
            out[String(name.dropLast(5))] = r
        }
    }
    return out
}

/// What a hook event says the session is doing; nil for events that don't say.
func agentState(hook r: HookRecord) -> AgentState? {
    switch r.event {
    case "UserPromptSubmit", "PostToolUse": .working
    case "PermissionRequest": .waiting
    case "Stop", "StopFailure": .idle
    case "SessionEnd": .inactive
    case "Notification":
        switch r.kind {
        case "idle_prompt": .idle
        case let k? where HookRecord.stateNotifications.contains(k): .waiting
        default: nil
        }
    default: nil
    }
}

/// Hooks fire on prompts, permission requests and turn ends but not on every step, so the
/// transcript still tells whether work went on after the last hook. With hooks, transcript
/// silence after a tool call no longer means a prompt: hooks report those.
func combinedAgentState(hook: HookRecord?, transcript: AgentState, transcriptModified: Date) -> (state: AgentState, exact: Bool) {
    guard let hook, let h = agentState(hook: hook) else { return (transcript, false) }
    let grew = transcriptModified.timeIntervalSince(hook.date) > 3
    let working = transcript == .waiting ? AgentState.working : transcript
    switch h {
    case .inactive: return (.inactive, true)
    case .waiting: return grew ? (working, false) : (.waiting, true)
    case .idle: return grew && transcript == .working ? (.working, false) : (.idle, true)
    case .working: return (working, false)
    }
}

// MARK: - Context for sessions

/// What a session on `pr`'s branch is told about it: state, CI, reviews, and its plan row.
func agentContextText(pr: PullRequest, plan: ProjectPlan?, items: [PlanItem]) -> String {
    var lines = ["PR Watch: status of this branch's pull request \(pr.repo)\(pr.ref) “\(pr.title)”."]
    lines.append(pr.isDraft ? "- Draft." : "- Open, ready for review.")
    let failing = pr.checks.filter { $0.state.isFailure && !pr.ignoredFailures.contains($0) }.map(\.name)
    switch pr.ciState {
    case .failure, .error: lines.append("- CI failing" + (failing.isEmpty ? "." : ": \(failing.prefix(8).joined(separator: ", ")).") )
    case .pending, .expected: lines.append("- CI running.")
    case .success: lines.append("- CI passing.")
    case nil: break
    }
    var review: [String] = []
    if !pr.approvers.isEmpty { review.append("approved by \(pr.approvers.joined(separator: ", "))") }
    if !pr.changeRequesters.isEmpty { review.append("changes requested by \(pr.changeRequesters.joined(separator: ", "))") }
    if !pr.pendingReviewers.isEmpty { review.append("waiting on \(pr.pendingReviewers.joined(separator: ", "))") }
    if pr.unresolvedThreads > 0 {
        review.append("\(pr.unresolvedThreads) unresolved thread(s)" + (pr.awaitingMyReply > 0 ? ", \(pr.awaitingMyReply) awaiting your reply" : ""))
    }
    if !review.isEmpty { lines.append("- Reviews: " + review.joined(separator: "; ") + ".") }
    if pr.mergeable == .conflicting { lines.append("- Merge conflict with \(pr.baseBranch ?? "the base branch").") }

    if let plan, let item = items.first(where: { plan.ref(of: $0.row)?.lowercased() == "\(pr.repo)#\(pr.number)".lowercased() }) {
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func name(_ id: String) -> String {
            guard let i = byId[id] else { return id }
            return i.row.displayLabel + (i.row.pr.map { " (#\($0), \(i.status.label.lowercased()))" } ?? " (\(i.status.label.lowercased()))")
        }
        var row = "- Plan “\(plan.title)”, lane \(item.row.lane ?? "?"), row \(item.row.displayLabel)"
        switch item.readiness {
        case .blocked(let waits)?: row += ": waits on \(waits.map(name).joined(separator: ", ")) to merge first."
        case .merge?: row += ": approved and green, ready to merge."
        case .met?, .start?: row += ": its dependencies are merged."
        case nil: row += "."
        }
        lines.append(row)
        let unblocks = items.filter { ($0.row.deps ?? []).contains(item.id) && $0.status != .done }.map(\.row.displayLabel)
        if !unblocks.isEmpty { lines.append("- Unblocks: \(unblocks.joined(separator: ", ")).") }
        if let note = item.row.note, !note.isEmpty { lines.append("- Plan note: \(note)") }
    }
    return lines.joined(separator: "\n")
}

/// Writes `context.json` for the helper: every local worktree and agent folder whose branch
/// has an open PR gets that PR's status.
@MainActor
final class HookContextExporter {
    private let prs: PRStore, plans: PlanStore, projects: ProjectStore, agents: AgentStore
    private var last: HookContext?
    private var timer: Timer?

    init(prs: PRStore, plans: PlanStore, projects: ProjectStore, agents: AgentStore) {
        self.prs = prs; self.plans = plans; self.projects = projects; self.agents = agents
    }

    /// Also on a timer: new worktrees and sessions show up between PR polls.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.export() }
        }
    }

    func export() {
        let settings = prs.settings
        var paths: [String: String] = [:]
        if settings.agentContext, !settings.demoMode {
            let all = prs.pullRequests + prs.plannedPRs
            let planItems = plans.plans.map { ($0, plans.items($0)) }
            func text(_ pr: PullRequest) -> String {
                let ref = "\(pr.repo)#\(pr.number)".lowercased()
                let hit = planItems.first { p in p.1.contains { p.0.ref(of: $0.row)?.lowercased() == ref } }
                return agentContextText(pr: pr, plan: hit?.0, items: hit?.1 ?? [])
            }
            for p in projects.projects {
                if let pr = all.first(where: { $0.repo == p.repo && $0.headBranch == p.branch && p.branch != nil }) {
                    paths[p.path] = text(pr)
                }
            }
            for s in agents.sessions where paths[s.cwd] == nil {
                if let pr = all.first(where: s.works(on:)) { paths[s.cwd] = text(pr) }
            }
        }
        let ctx = HookContext(paths: paths)
        guard ctx != last else { return }
        let url = HookPaths.context(HookPaths.base)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(ctx), (try? data.write(to: url, options: .atomic)) != nil else { return }
        last = ctx
    }
}
