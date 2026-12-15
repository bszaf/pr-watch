import Foundation
import Observation
import HookKit

/// Live Claude Code sessions, read (never written) from their transcripts under
/// `~/.claude/projects`, sharpened by the hook records when PR Watch's hooks are installed.
/// Re-scanned every few seconds and whenever a hook fires; only appended bytes are parsed.
@MainActor
@Observable
final class AgentStore {
    private(set) var sessions: [AgentSession] = []
    let settings: AppSettings

    private var files: [String: TranscriptFile] = [:]
    private var repoByCwd: [String: String?] = [:]
    private var timer: Timer?
    private var isScanning = false
    private var didInitialScan = false
    private let root: String
    private var watcher: DispatchSourceFileSystemObject?
    private var rescan: DispatchWorkItem?
    private var lastPRCreated: Int64 = 0
    /// A session just ran `gh pr create`.
    var onPRCreated: () -> Void = {}

    init(settings: AppSettings, root: String = TranscriptScanner.defaultRoot) {
        self.settings = settings
        self.root = root
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.scan() }
        }
        Task { await scan() }
        watchHooks()
    }

    private func watchHooks() {
        let dir = HookPaths.state(HookPaths.base)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            rescan?.cancel()
            let work = DispatchWorkItem { Task { @MainActor in await self.scan() } }
            rescan = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// A running session (one with a terminal) working on `pr` — where a handoff goes.
    func liveSession(for pr: PullRequest) -> AgentSession? {
        sessions.first { $0.tty != nil && $0.works(on: pr) }
    }

    /// A running session in folder `path` or inside it.
    func liveSession(inFolder path: String) -> AgentSession? {
        sessions.first { $0.tty != nil && ($0.cwd == path || $0.cwd.hasPrefix(path + "/")) }
    }

    /// The most pressing session whose folder is `path` or inside it.
    func session(inFolder path: String) -> AgentSession? {
        sessions.first { $0.cwd == path || $0.cwd.hasPrefix(path + "/") }
    }

    /// The most pressing session working on `pr`, if any.
    func session(for pr: PullRequest) -> AgentSession? {
        sessions.first { $0.works(on: pr) }
    }

    func scan() async {
        if settings.demoMode { sessions = DemoData.agentSessions; return }
        guard settings.watchAgents else {
            sessions = []; files = [:]; didInitialScan = false
            return
        }
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let (root, cache, knownRepos) = (self.root, files, repoByCwd)
        let now = Date()
        let (scanned, repos, procs, hooks) = await runBlocking { () -> ([String: TranscriptFile], [String: String?], [ClaudeProcesses.Proc], [String: HookRecord]) in
            let scanned = TranscriptScanner.scan(root: root, cache: cache, now: now)
            let hooks = readHookRecords(now: now)
            let procs = ClaudeProcesses.running()
            var repos = knownRepos
            for cwd in Set(scanned.values.compactMap(\.summary.cwd)) where repos[cwd] == nil {
                repos[cwd] = .some(TranscriptScanner.repo(at: cwd))
            }
            return (scanned, repos, procs, hooks)
        }
        files = scanned
        repoByCwd = repos

        var next = scanned.compactMap { path, file -> AgentSession? in
            let s = file.summary
            guard let cwd = s.cwd, s.phase != nil else { return nil }   // never had a turn
            let id = s.sessionId ?? path
            let hook = hooks[id]
            let (state, exact) = combinedAgentState(
                hook: hook,
                transcript: agentState(phase: s.phase, quietFor: now.timeIntervalSince(file.modified),
                                       bypassPermissions: s.bypassPermissions),
                transcriptModified: file.modified)
            return AgentSession(
                id: id, title: s.title, lastPrompt: s.lastPrompt, cwd: cwd,
                branch: s.branch, repo: repos[cwd] ?? nil, prLinks: s.prLinks,
                lastActivity: max(file.modified, hook?.date ?? .distantPast),
                state: state, exact: exact,
                waitingReason: state == .waiting && exact ? hook?.message : nil)
        }
        let created = hooks.values.filter { $0.prCreated == true }.map(\.t).max() ?? 0
        if created > lastPRCreated {
            if lastPRCreated > 0 || now.timeIntervalSince1970 * 1000 - Double(created) < 60_000 { onPRCreated() }
            lastPRCreated = created
        }
        let ttys = ClaudeProcesses.ttys(
            for: next.map { .init(id: $0.id, cwd: $0.cwd, lastActivity: $0.lastActivity) }, procs: procs)
        for i in next.indices { next[i].tty = ttys[next[i].id] }
        next = next
            .filter { $0.matches(repoFilters: settings.repoFilters) }
            .sorted { ($0.state, $1.lastActivity) < ($1.state, $0.lastActivity) }

        if didInitialScan && settings.notifyAgents {
            let previous = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            for s in next {
                if let n = agentNotification(from: previous[s.id], to: s.state, session: s) {
                    Notifier.notify(title: n.title, body: n.body)
                }
            }
        }
        sessions = next
        didInitialScan = true
    }
}
