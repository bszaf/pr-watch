import Foundation
import Observation

/// Ids for the lookup request: the live ones Linear didn't already return, then merged ones not
/// known closed (a merged row's closed ticket is settled), at most `limit`.
func lookupIds(live: [String], merged: [String], have: [String: LinearIssue], cached: [String: LinearIssue],
               limit: Int = 100) -> [String] {
    var seen = Set(have.keys)
    let settled = { (id: String) in cached[id].map { !$0.isOpen } ?? false }
    let wanted = live.map { $0.uppercased() } + merged.map { $0.uppercased() }.filter { !settled($0) }
    return Array(wanted.filter { seen.insert($0).inserted }.prefix(limit))
}

/// Linear tickets, fetched every three minutes on a cadence of their own (GitHub failing never
/// blanks Linear, nor the reverse). Two requests a cycle; errors back off, a rate limit waits for
/// its reset. Without a key it holds nothing and the app works from names alone.
@MainActor
@Observable
final class LinearStore {
    private(set) var data = LinearData()
    private(set) var hasKey: Bool
    private(set) var lastSync: Date?
    private(set) var error: String?
    private(set) var isRefreshing = false
    private(set) var pausedUntil: Date?
    let settings: AppSettings

    /// Ticket ids the app has seen: on open work, and on merged rows and my recent merges.
    var referenced: () -> (live: [String], merged: [String]) = { ([], []) }
    /// The plans' `linearProject` values.
    var projects: () -> [String] = { [] }
    /// Runs after every sync attempt.
    var onRefresh: () -> Void = {}

    static let interval: TimeInterval = 180
    private var timer: Timer?
    private var failures = 0
    private var limited = false
    private let assignedKey = "linearAssigned"

    init(settings: AppSettings) {
        self.settings = settings
        hasKey = !settings.demoMode && Keychain.readToken(account: LinearClient.keychainAccount) != nil
    }

    func start() {
        guard timer == nil else { return }
        Task { await refresh() }
    }

    private func schedule(_ delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(delay, 5), repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    /// A manual refresh skips the error backoff, not a rate limit.
    func refresh(manual: Bool = false) async {
        guard !isRefreshing else { return }
        if settings.demoMode { loadDemo(); return }
        guard let key = Keychain.readToken(account: LinearClient.keychainAccount) else {
            if hasKey || lastSync != nil { (hasKey, data, lastSync, error) = (false, LinearData(), nil, nil) }
            schedule(Self.interval)
            onRefresh()
            return
        }
        hasKey = true
        if let until = pausedUntil, until > Date(), limited || !manual {
            schedule(until.timeIntervalSinceNow)
            return
        }
        isRefreshing = true
        let client = LinearClient(key: key)
        do {
            let refs = referenced()
            let teams = data.teamKeys.union((refs.live + refs.merged).map { String($0.uppercased().prefix { $0 != "-" }) })
            var (next, budget) = try await client.mine(projects: Array(Set(projects())).sorted(), teamKeys: teams)
            let ids = lookupIds(live: refs.live, merged: refs.merged, have: next.issues, cached: data.issues)
            if !ids.isEmpty {
                let (found, b) = try await client.lookup(ids)
                budget = b
                for issue in found { next.issues[issue.identifier.uppercased()] = issue }
            }
            for id in refs.merged.map({ $0.uppercased() }) where next.issues[id] == nil {
                if let old = data.issues[id], !old.isOpen { next.issues[id] = old }
            }
            notifyAssigned(next)
            (data, lastSync, error, failures) = (next, Date(), nil, 0)
            pausedUntil = (budget.remaining ?? .max) < 20 ? budget.reset : nil
            limited = pausedUntil != nil
        } catch {
            failures += 1
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if case .rateLimited(let until)? = error as? LinearError {
                (pausedUntil, limited) = (until ?? Date().addingTimeInterval(600), true)
            } else {
                (pausedUntil, limited) = (Date().addingTimeInterval(min(Self.interval * pow(2, Double(failures - 1)), 1800)), false)
            }
        }
        isRefreshing = false
        schedule(pausedUntil.map { max($0.timeIntervalSinceNow, Self.interval) } ?? Self.interval)
        onRefresh()
    }

    private func notifyAssigned(_ next: LinearData) {
        let mine = next.issues.values.filter { next.isMine($0) && $0.isOpen }
        let previous = UserDefaults.standard.stringArray(forKey: assignedKey).map(Set.init)
        if settings.notifyTicketAssigned {
            for issue in newlyAssigned(mine, previous: previous).prefix(5) {
                Notifier.notify(title: "📋 Assigned to you — \(issue.identifier)", body: issue.title, url: issue.url)
            }
        }
        UserDefaults.standard.set(mine.map(\.identifier).sorted(), forKey: assignedKey)
    }

    private func loadDemo() {
        timer?.invalidate()
        (data, hasKey, lastSync, error, pausedUntil) = (DemoData.linear, true, Date(), nil, nil)
        onRefresh()
    }

    // MARK: Key

    /// Stores `key` in the Keychain and syncs; a new key is a new viewer, so assignment history resets.
    func save(key: String) -> Bool {
        guard Keychain.setToken(key, account: LinearClient.keychainAccount) else { return false }
        UserDefaults.standard.removeObject(forKey: assignedKey)
        (hasKey, pausedUntil, failures) = (true, nil, 0)
        Task { await refresh() }
        return true
    }

    func removeKey() {
        Keychain.deleteToken(account: LinearClient.keychainAccount)
        UserDefaults.standard.removeObject(forKey: assignedKey)
        (pausedUntil, failures) = (nil, 0)
        Task { await refresh() }
    }

    /// The viewer's name for `key`, or the stored key when nil.
    func test(key: String?) async throws -> String {
        guard let key = key ?? Keychain.readToken(account: LinearClient.keychainAccount) else {
            throw LinearError.graphql("no key saved")
        }
        return try await LinearClient(key: key).viewerName()
    }

    // MARK: Writes, only from a click

    func move(issue: String, to state: String) async {
        guard let key = Keychain.readToken(account: LinearClient.keychainAccount) else { return }
        do {
            try await LinearClient(key: key).move(issue: issue, to: state)
            pausedUntil = nil
            await refresh()
        } catch {
            Notifier.notify(title: "Couldn't move the ticket",
                            body: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

/// Banners for Out of sync cases that appear on my items. A case is new when it wasn't listed in
/// the last day, so a source loading late (local scan, Linear's first sync) doesn't re-announce
/// what was already known; nothing is announced before both PR and Linear data are in.
@MainActor
final class SyncWatch {
    private let prs: PRStore, plans: PlanStore, projects: ProjectStore, agents: AgentStore, linear: LinearStore
    private let seenKey = "syncSeen"
    private static let memory: TimeInterval = 86400

    init(prs: PRStore, plans: PlanStore, projects: ProjectStore, agents: AgentStore, linear: LinearStore) {
        (self.prs, self.plans, self.projects, self.agents, self.linear) = (prs, plans, projects, agents, linear)
    }

    func check() {
        let settings = prs.settings
        guard !settings.demoMode, prs.lastUpdated != nil, !linear.hasKey || linear.lastSync != nil else { return }
        let items = WorkBoard.items(prs, plans, projects, agents, linear)
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = WorkBoard.sync(items, plans, linear, ignored: settings.ignoredSync).shown
            .filter { $0.items.first.flatMap { byId[$0] }?.desk != .review }
        let now = Date()
        var seen = (UserDefaults.standard.dictionary(forKey: seenKey) as? [String: Date] ?? [:])
            .filter { now.timeIntervalSince($0.value) < Self.memory }
        let fresh = newSyncIssues(mine, previous: UserDefaults.standard.object(forKey: seenKey) == nil ? nil : Set(seen.keys))
        if settings.notifyOutOfSync {
            if fresh.count > 3 {
                Notifier.notify(title: "🔄 \(fresh.count) items out of sync", body: fresh.map(\.kind.title).joined(separator: " · "))
            } else {
                for issue in fresh { Notifier.notify(title: "🔄 Out of sync — \(issue.kind.title)", body: issue.detail) }
            }
        }
        for issue in mine { seen[issue.id] = now }
        UserDefaults.standard.set(seen, forKey: seenKey)
    }
}
