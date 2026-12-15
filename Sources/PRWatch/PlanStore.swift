import Foundation
import Observation

/// Project plans from `<planFolder>/*.plan.json`, re-read when a file changes. After every PR
/// poll it writes each plan's `<name>.live.json` for the board, adds my new PRs that belong to a
/// plan, and notifies when a row gets unblocked or ready to merge.
@MainActor
@Observable
final class PlanStore {
    private(set) var plans: [ProjectPlan] = []
    private(set) var errors: [String: String] = [:]   // file name → why it didn't load
    let settings: AppSettings

    private let prs: PRStore
    private var stamps: [String: Date] = [:]
    private var timer: Timer?
    private var written: [String: [String: BoardLive]] = [:]
    private var readiness: [String: String]
    private let readinessKey = "planReadiness"

    init(settings: AppSettings, prs: PRStore) {
        self.settings = settings
        self.prs = prs
        readiness = UserDefaults.standard.dictionary(forKey: readinessKey) as? [String: String] ?? [:]
        prs.planRefs = { [weak self] in self?.refs ?? [] }
        reload()   // before the first poll, so it already asks about plan PRs
    }

    var folder: String { (settings.planFolder as NSString).expandingTildeInPath }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        reload()
    }

    /// Rows still worth asking GitHub about: those with a PR the plan doesn't already call merged.
    var refs: [String] {
        var seen = Set<String>()
        return plans.flatMap { plan in
            plan.file.prs.filter { $0.planStatus != .done }.compactMap { plan.ref(of: $0) }
        }.filter { seen.insert($0.lowercased()).inserted }
    }

    func items(_ plan: ProjectPlan) -> [PlanItem] {
        resolvePlan(plan) { [prs] row in plan.ref(of: row).flatMap(prs.planLive) }
    }

    func reload() {
        if settings.demoMode {
            if plans != [DemoData.plan] { plans = [DemoData.plan]; stamps = [:] }
            errors = [:]
            return
        }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".plan.json") }.sorted()
        var next: [ProjectPlan] = []
        var nextStamps: [String: Date] = [:]
        var nextErrors: [String: String] = [:]
        for name in names {
            let path = (folder as NSString).appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast
            nextStamps[path] = modified
            if stamps[path] == modified, let plan = plans.first(where: { $0.id == path }) {
                next.append(plan)
                continue
            }
            do {
                let file = try JSONDecoder().decode(PlanFile.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                next.append(ProjectPlan(id: path, file: file))
            } catch {
                nextErrors[name] = describe(error)
                if let old = plans.first(where: { $0.id == path }) { next.append(old) }   // keep the last good copy
            }
        }
        let oldRefs = Set(refs.map { $0.lowercased() })
        stamps = nextStamps
        errors = nextErrors
        if next != plans { plans = next }
        // A row that just got a PR shouldn't wait a whole idle interval for its state.
        if !Set(refs.map { $0.lowercased() }).isSubset(of: oldRefs) {
            Task { await prs.refresh() }
        }
    }

    /// Called by `PRStore` after each poll.
    func afterRefresh() {
        reload()
        guard !settings.demoMode, prs.providerStatus[.github]?.error == nil else { return }
        var added = false
        for plan in plans {
            let live: (PlanRow) -> PlanLive? = { [prs] row in plan.ref(of: row).flatMap(prs.planLive) }
            writeLive(plan, boardLive(plan, live: live))

            if settings.planAutoAdd, errors[(plan.id as NSString).lastPathComponent] == nil {
                let rows = newPlanRows(plan, mine: prs.pullRequests.filter(\.isMine))
                if !rows.isEmpty, (try? appendRows(rows, toPlanAt: plan.id)) != nil {
                    added = true
                    for row in rows {
                        Notifier.notify(title: "➕ Added to \(plan.title) — \(row.displayLabel) \(row.title ?? "")",
                                        body: "Lane \(row.lane ?? "new"); set its deps in the plan file.",
                                        url: prs.planLive(plan.ref(of: row) ?? "").flatMap { if case .open(let pr) = $0 { pr.url } else { nil } })
                    }
                }
            }

            let items = resolvePlan(plan, live: live)
            let prefix = plan.slug + "/"
            let previous = readiness.filter { $0.key.hasPrefix(prefix) }
            if settings.notifyPlan, !previous.isEmpty {
                let old = Dictionary(previous.map { (String($0.key.dropFirst(prefix.count)), $0.value) }, uniquingKeysWith: { a, _ in a })
                for n in planNotifications(plan, items: items, previous: old) {
                    Notifier.notify(title: n.title, body: n.body, url: plan.file.boardUrl)
                }
            }
            readiness = readiness.filter { !$0.key.hasPrefix(prefix) }
            for item in items { readiness[prefix + item.id] = item.readiness?.key ?? "done" }
        }
        UserDefaults.standard.set(readiness, forKey: readinessKey)
        if added { reload() }
    }

    /// Rewrites `<name>.live.json` only when a PR's state moved, so a watcher of the file sees
    /// real changes and not just a new timestamp.
    private func writeLive(_ plan: ProjectPlan, _ entries: [String: BoardLive]) {
        guard !entries.isEmpty else { return }
        if written[plan.id] == nil,
           let data = FileManager.default.contents(atPath: plan.livePath),
           let old = try? JSONDecoder().decode(BoardLiveFile.self, from: data) {
            written[plan.id] = old.prs
        }
        guard written[plan.id] != entries else { return }
        let file = BoardLiveFile(updatedAt: ISO8601DateFormatter().string(from: Date()), prs: entries)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(file),
              (try? data.write(to: URL(fileURLWithPath: plan.livePath), options: .atomic)) != nil else { return }
        written[plan.id] = entries
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let c): return "Not valid JSON: \(c.debugDescription)"
        case DecodingError.keyNotFound(let k, let c): return "Missing “\(k.stringValue)” at \(path(c))"
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c): return "\(c.debugDescription) at \(path(c))"
        default: return error.localizedDescription
        }
    }

    private func path(_ c: DecodingError.Context) -> String {
        c.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
    }
}
