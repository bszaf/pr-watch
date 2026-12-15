import Testing
import Foundation
@testable import PRWatch

@Suite struct DemoDataTests {
    /// Demo mode is a visual reference, so its fixtures must exercise every scenario the
    /// real views can render. This guards against the dataset silently going stale.
    @Test func coversEveryRenderedScenario() {
        let prs = DemoData.pullRequests

        // CI: every settled/in-flight state plus the "no checks" (nil) case.
        let ci = Set(prs.map(\.ciState))
        for state in [CheckState.success, .failure, .error, .pending, .expected] {
            #expect(ci.contains(state))
        }
        #expect(ci.contains(nil))

        // Every review decision, and every kind of reviewer list.
        #expect(Set(prs.compactMap(\.reviewDecision)) == [.approved, .changesRequested, .reviewRequired])
        #expect(prs.contains { !$0.approvers.isEmpty })
        #expect(prs.contains { !$0.changeRequesters.isEmpty })
        #expect(prs.contains { !$0.pendingReviewers.isEmpty })
        #expect(prs.contains { $0.approvers.isEmpty && $0.changeRequesters.isEmpty && $0.pendingReviewers.isEmpty })

        // Draft + merge conflict glyphs.
        #expect(prs.contains { $0.isDraft })
        #expect(prs.contains { $0.mergeable == .conflicting })

        // Every relation badge / tab-routing reason.
        var relations = Set<PRRelation>()
        prs.forEach { relations.formUnion($0.relations) }
        #expect(relations == [.authored, .reviewDirect, .reviewTeam, .mentioned, .watched, .planned])

        // Both providers (so `#123` and `!123` refs both render).
        #expect(Set(prs.map(\.provider)) == [.github, .gitlab])

        // Metadata rows in the expanded detail.
        #expect(prs.allSatisfy { $0.baseBranch != nil && $0.additions != nil && $0.deletions != nil })
        #expect(prs.contains { !$0.labels.isEmpty })
        #expect(prs.contains { ($0.comments ?? 0) > 0 })

        // Comment-only reviews + unresolved thread badges (awaiting my reply, and not).
        #expect(prs.contains { !$0.commentedReviewers.isEmpty })
        #expect(prs.contains { $0.unresolvedThreads > 0 && $0.awaitingMyReply > 0 })
        #expect(prs.contains { $0.unresolvedThreads > 0 && $0.awaitingMyReply == 0 })

        // Failing checks in the detail: a red PR, one green only through an ignored check, and a
        // list cut off at the fetch cap.
        let applied = prs.map { $0.applyingIgnoredChecks(DemoData.ignoredChecks[$0.repo] ?? []) }
        #expect(applied.contains { $0.ciState?.isFailure == true && $0.checks.contains { $0.state.isFailure } })
        #expect(applied.contains { $0.ciState == .success && !$0.ignoredFailures.isEmpty })
        #expect(prs.contains { !$0.checksComplete })

        // Every activity kind appears in the feed — can't silently rot.
        #expect(Set(DemoData.activity.map(\.kind)) == Set(ActivityKind.allCases))

        // Every agent state, and both ways a session attaches to a PR (link, head branch).
        let agents = DemoData.agentSessions
        #expect(Set(agents.map(\.state)) == Set(AgentState.allCases))
        #expect(agents.contains { s in !s.prLinks.isEmpty && prs.contains { s.works(on: $0) } })
        #expect(agents.contains { s in s.prLinks.isEmpty && prs.contains { s.works(on: $0) } })
        #expect(agents.contains { $0.tty != nil } && agents.contains { $0.tty == nil })
        // "Needs you" from a hook and "may need you" guessed from the transcript.
        #expect(agents.contains { $0.state == .waiting && $0.exact && $0.waitingReason != nil })
        #expect(agents.contains { $0.state == .waiting && !$0.exact })

        // The plan renders every status, readiness, a closed PR, soft deps, and another repo's PR.
        let plan = DemoData.plan
        let live = Dictionary((prs + DemoData.plannedPRs).map { ("\($0.repo)#\($0.number)".lowercased(), PlanLive.open($0)) },
                              uniquingKeysWith: { a, _ in a })
            .merging(DemoData.planFinal.mapValues { $0 == "MERGED" ? PlanLive.merged : .closed }) { a, _ in a }
        let items = resolvePlan(plan) { row in plan.ref(of: row).flatMap { live[$0.lowercased()] } }
        #expect(Set(items.map(\.status)) == Set(PlanStatus.allCases))
        #expect(Set(items.compactMap { $0.readiness?.key }) == ["merge", "met", "start", "blocked"])
        #expect(items.contains { $0.closed })
        #expect(plan.file.prs.contains { !($0.soft ?? []).isEmpty })
        #expect(items.contains { $0.row.repo != nil && $0.pr != nil })
        #expect(items.contains { $0.pr?.ciState?.isFailure == true } && items.contains { $0.row.next == true })
        #expect(DemoData.plannedPRs.allSatisfy { $0.relations == [.planned] })

        // Worktree states: uncommitted changes, and a feature branch with no PR (with an agent in it).
        let projects = DemoData.projects
        #expect(projects.contains { $0.changedFiles > 0 })
        let noPR = projects.filter { p in p.isActiveWithoutPR(now: Date()) && !prs.contains { $0.repo == p.repo && $0.headBranch == p.branch } }
        #expect(noPR.contains { p in agents.contains { $0.cwd == p.path } })

        // Today's progress has something merged of mine, and PRs that need an agent.
        let mergedAt = DemoData.activity.first { $0.kind == .merged }?.date ?? .distantPast
        #expect(dailyProgress(activity: DemoData.activity, prs: prs, agents: agents, now: mergedAt).merged > 0)
        #expect(prs.contains { $0.isMine && $0.needsAgent })

        // Every desk × tier; a review is never mine to move, so it is never ready to move.
        let work = workItems(prs: prs, plans: [(plan: plan, items: items)], worktrees: projects, sessions: agents, now: Date())
        let combos = Set(work.map { "\($0.desk)/\($0.tier)" })
        for desk in Desk.allCases {
            for tier in AttentionTier.allCases where !(desk == .review && tier == .ready) {
                #expect(combos.contains("\(desk)/\(tier)"))
            }
        }
        // Each row kind Needs me renders: PR, plan row, branch, agent alone.
        #expect(work.contains { $0.pr != nil })
        #expect(work.contains { $0.pr == nil && $0.planItem != nil })
        #expect(work.contains { $0.pr == nil && $0.planItem == nil && $0.worktree != nil })
        #expect(work.contains { $0.pr == nil && $0.planItem == nil && $0.worktree == nil })
        // A review joined to a plan row by ticket, and a PR in the project beside its rows.
        #expect(work.contains { $0.desk == .project && $0.planItem != nil && $0.pr?.isReview == true })
        #expect(work.contains { $0.desk == .project && $0.planItem == nil && $0.pr != nil })
        // Every sidebar list has rows: PRs and tasks, Branches without a PR, Requested from me,
        // Mentions and watched.
        #expect(work.contains { $0.desk == .solo && $0.pr != nil })
        #expect(work.contains { $0.desk == .solo && $0.pr == nil && $0.worktree != nil })
        #expect(work.contains { $0.desk == .review && $0.pr?.isReview == true })
        #expect(work.contains { $0.desk == .review && $0.pr?.isReview == false })

        // Every Out of sync case, and every link strip mark.
        let plans = DemoData.plans.map { p in
            (plan: p, items: resolvePlan(p) { row in p.ref(of: row).flatMap { live[$0.lowercased()] } })
        }
        let all = workItems(prs: prs, plans: plans, worktrees: projects, sessions: agents, now: Date(), linear: DemoData.linear)
        let issues = syncIssues(items: all, plans: DemoData.plans, linear: DemoData.linear)
        #expect(Set(issues.map(\.kind)) == Set(SyncKind.allCases))
        #expect(SyncKind.allCases.allSatisfy { kind in issues.contains { $0.kind == kind && !$0.steps.isEmpty } })
        // Linear: ticket-only items in Solo (started, and to start) and in a project, a merged row
        // kept by its open ticket, and a review listed under a project through its ticket's project.
        #expect(all.contains { $0.desk == .solo && $0.issue != nil && $0.pr == nil && $0.tier == .now })
        #expect(all.contains { $0.desk == .solo && $0.issue != nil && $0.pr == nil && $0.tier == .ready })
        #expect(all.contains { $0.desk == .project && $0.issue != nil && $0.pr == nil && $0.planItem == nil })
        #expect(all.contains { $0.merged != nil && $0.planItem?.readiness == nil })
        #expect(all.contains { $0.desk == .project && $0.planItem == nil && $0.pr?.isReview == true })
        let disagree = disagreements(issues)
        let marks = Set(all.flatMap { linkMarks($0, disagree: disagree[$0.id] ?? []) })
        #expect(marks == [.present, .missing, .disagree])
    }

    /// Demo mode populates the stores locally (no network) and the demo worktree
    /// correlates to a demo PR so the worktree/terminal chip and reverse PR chip show.
    @MainActor @Test func demoModePopulatesStoresAndCorrelatesProject() async {
        ActivityStore.overrideURL = ActivityStore.freshScratchURL()
        defer { ActivityStore.overrideURL = nil }
        let settings = AppSettings()
        settings.demoMode = true
        defer { settings.demoMode = false }
        let store = PRStore(settings: settings)
        let projects = ProjectStore(settings: settings)

        await store.refresh()
        await projects.scan()

        #expect(!store.pullRequests.isEmpty)
        #expect(!store.activity.isEmpty)
        #expect(store.nextPollDate == nil)   // polling is stopped while in demo mode
        #expect(store.lastError == nil)
        #expect(store.pullRequests.contains { $0.ciState == .success && !$0.ignoredFailures.isEmpty })

        // Some demo PR maps to a demo local project via repo + head branch.
        #expect(store.pullRequests.contains { projects.project(for: $0) != nil })
    }
}
