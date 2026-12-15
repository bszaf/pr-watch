import Testing
import Foundation
@testable import PRWatch

private func wpr(_ number: Int, repo: String = "o/app", title: String? = nil, branch: String = "me/x",
                 provider: Provider = .github, relations: Set<PRRelation> = [.authored], draft: Bool = false,
                 ci: CheckState? = .pending, review: ReviewDecision? = nil, mergeable: Mergeable = .mergeable,
                 awaiting: Int = 0) -> PullRequest {
    var p = PullRequest(
        id: "\(provider.rawValue):\(repo)#\(number)", provider: provider, number: number, title: title ?? "PR \(number)",
        url: "https://example.com/\(number)", isDraft: draft, repo: repo,
        author: relations.contains(.authored) ? "me" : "bob", headBranch: branch, reviewDecision: review,
        mergeable: mergeable, ciState: ci, approvers: [], changeRequesters: [], pendingReviewers: [],
        baseBranch: "main", additions: nil, deletions: nil, labels: [], comments: nil, updatedAt: nil)
    p.relations = relations
    p.awaitingMyReply = awaiting
    return p
}

private func wrow(_ id: String, deps: [String] = [], pr: Int? = nil, ticket: String? = nil,
                  status: PlanStatus = .todo) -> PlanRow {
    PlanRow(id: id, label: id.uppercased(), title: "Row \(id)", lane: "a", order: 0, deps: deps, pr: pr,
            ticket: ticket, status: status.rawValue)
}

private func wplan(_ rows: [PlanRow]) -> ProjectPlan {
    ProjectPlan(id: "/p/demo.plan.json", file: PlanFile(title: "Demo", repo: "o/app", prs: rows))
}

private func wagent(_ id: String, _ state: AgentState, cwd: String = "/w/none", branch: String? = nil,
                    exact: Bool = false, reason: String? = nil) -> AgentSession {
    AgentSession(id: id, title: id, lastPrompt: nil, cwd: cwd, branch: branch, repo: "o/app", prLinks: [],
                 lastActivity: .distantPast, state: state, exact: exact, waitingReason: reason)
}

private func wtree(_ path: String, branch: String, changed: Int = 1) -> LocalProject {
    LocalProject(id: path, name: path, path: path, branch: branch, repo: "o/app", changedFiles: changed,
                 defaultBranch: "main")
}

/// Plan PRs resolve against `open`, like `PlanStore.items` does against the poll.
private func items(prs: [PullRequest] = [], rows: [PlanRow] = [], merged: Set<Int> = [],
                   trees: [LocalProject] = [], agents: [AgentSession] = []) -> [WorkItem] {
    let plan = wplan(rows)
    let planItems = resolvePlan(plan) { row in
        guard let n = row.pr else { return nil }
        if merged.contains(n) { return .merged }
        return prs.first { $0.number == n }.map(PlanLive.open)
    }
    return workItems(prs: prs, plans: rows.isEmpty ? [] : [(plan, planItems)], worktrees: trees,
                     sessions: agents, now: Date())
}

@Suite struct TicketTests {
    @Test func onlyKnownTeamKeysReadAsTickets() {
        let keys: Set<String> = ["RVR"]
        #expect(ticketId(title: nil, branch: "octocat/node-20", keys: keys) == nil)
        #expect(ticketId(title: nil, branch: "me/rvr-12-photo", keys: keys) == "RVR-12")
        #expect(ticketId(title: "feat(RVR-7): x", branch: "me/rvr-12-photo", keys: keys) == "RVR-7")
    }

    @Test func keysComeFromPlanTicketsAndCommitScopes() {
        let keys = ticketKeys(planTickets: ["ACME-1"], titles: ["feat(RVR-27341): [6.2] Upload", "Bump UTF-8 handling"])
        #expect(keys == ["ACME", "RVR"])
    }
}

@Suite struct WorkItemJoinTests {
    @Test func prJoinsItsPlanRowByRefAndMergedRowsDrop() {
        let mine = wpr(5)
        let out = items(prs: [mine], rows: [wrow("done", pr: 4, status: .done), wrow("x", pr: 5)], merged: [4])
        #expect(out.map(\.id) == ["/p/demo.plan.json#x"])
        #expect(out[0].pr == mine)
        #expect(out[0].desk == .project)
    }

    @Test func reviewCarryingAPlanTicketListsUnderTheProject() {
        let review = wpr(9, title: "feat(RVR-3): x", branch: "bob/y", relations: [.reviewDirect])
        let out = items(prs: [review], rows: [wrow("x", ticket: "RVR-3")])
        #expect(out.count == 1)
        #expect(out[0].planItem?.id == "x" && out[0].pr == review)
        #expect(out[0].desk == .project)
        #expect(out[0].tier == .now && out[0].reasons == ["Review requested"])
    }

    @Test func secondPRForATicketStaysInTheProjectBesideTheRow() {
        let out = items(prs: [wpr(5), wpr(6, branch: "me/rvr-3-more")], rows: [wrow("x", pr: 5, ticket: "RVR-3")])
        let extra = out.first { $0.pr?.number == 6 }
        #expect(out.count == 2)
        #expect(extra?.planItem == nil && extra?.plan != nil && extra?.ticket == "RVR-3")
        #expect(extra?.desk == .project)
    }

    @Test func branchesJoinTheirPROrStandAloneOnlyWhileActive() {
        let trees = [wtree("/w/a", branch: "me/x"), wtree("/w/b", branch: "me/new"), wtree("/w/c", branch: "me/old", changed: 0)]
        let out = items(prs: [wpr(5)], trees: trees)
        #expect(out.map(\.id) == ["github:o/app#5", "/w/b"])
        #expect(out[0].worktree?.path == "/w/a")
        #expect(out[1].desk == .solo && out[1].tier == .ready && out[1].reasons == ["No PR yet"])
    }

    @Test func prLessRowTakesTheBranchNamingItsTicket() {
        let out = items(rows: [wrow("x", ticket: "RVR-3")], trees: [wtree("/w/b", branch: "me/rvr-3-start")])
        #expect(out.count == 1 && out[0].worktree?.path == "/w/b")
    }

    @Test func sessionsAttachByBranchOrFolderAndOnlyLiveOrphansStand() {
        let agents = [
            wagent("onPR", .working, branch: "me/x"),
            wagent("inTree", .idle, cwd: "/w/b/sub"),
            wagent("orphan", .working),
            wagent("done", .idle),
            wagent("dead", .inactive, branch: "me/x"),
        ]
        let out = items(prs: [wpr(5)], trees: [wtree("/w/b", branch: "me/new")], agents: agents)
        #expect(out.map { $0.agents.map(\.id) } == [["onPR"], ["inTree"], ["orphan"]])
        #expect(out[2].desk == .solo && out[2].tier == .agents)
    }
}

@Suite struct AttentionTierTests {
    @Test func waitingAgentAndReviewRequestsNeedYouNow() {
        let out = items(prs: [wpr(5, ci: .failure), wpr(6, branch: "bob/y", relations: [.reviewTeam])],
                        agents: [wagent("a", .waiting, branch: "me/x", exact: true, reason: "Allow Bash?")])
        #expect(out[0].tier == .now && out[0].reasons == ["Agent needs you: Allow Bash?", "CI failed"])
        #expect(out[1].tier == .now && out[1].desk == .review && out[1].reasons == ["Review requested from your team"])
    }

    @Test func workingAgentTakesMyPRsProblems() {
        let out = items(prs: [wpr(5, ci: .failure)], agents: [wagent("a", .working, branch: "me/x")])
        #expect(out[0].tier == .agents && out[0].reasons == ["Agent working", "CI failed"])
    }

    @Test func myPRsProblemsNeedYouNow() {
        let out = items(prs: [wpr(5, ci: .error, review: .changesRequested, mergeable: .conflicting, awaiting: 2)],
                        agents: [wagent("a", .idle, branch: "me/x")])
        #expect(out[0].tier == .now)
        #expect(out[0].reasons == ["CI failed", "Merge conflict", "Changes requested", "2 threads await your reply", "Agent finished"])
    }

    @Test func readyToMoveFromApprovalOrPlanReadiness() {
        let out = items(prs: [wpr(1, ci: .success, review: .approved), wpr(2, branch: "me/y")],
                        rows: [wrow("met", pr: 2), wrow("start")])
        let reasons = Dictionary(out.map { ($0.pr?.number ?? 0, ($0.tier, $0.reasons)) }, uniquingKeysWith: { a, _ in a })
        #expect(reasons[1]?.0 == .ready && reasons[1]?.1 == ["Ready to merge"])
        #expect(reasons[2]?.0 == .ready && reasons[2]?.1 == ["Can go to master"])
        #expect(reasons[0]?.0 == .ready && reasons[0]?.1 == ["Can start"])
    }

    @Test func everythingElseWaitsOnOthers() {
        let out = items(prs: [wpr(1), wpr(2, branch: "b", relations: [.mentioned]), wpr(3, branch: "c", ci: .success)],
                        rows: [wrow("dep", pr: 3), wrow("x", deps: ["dep"])])
        let byId = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byId["/p/demo.plan.json#x"]?.reasons == ["Waits on DEP"])
        #expect(byId["github:o/app#1"]?.reasons == ["CI running"])
        #expect(byId["github:o/app#2"]?.reasons == ["Mentioned"])
        #expect(out.filter { $0.tier == .waiting }.count == 3)
    }
}

@Suite struct NeedsMeOrderTests {
    private func item(_ id: String, _ desk: Desk, _ tier: AttentionTier = .now, waiting: Bool = false) -> WorkItem {
        WorkItem(id: id, agents: waiting ? [wagent(id, .waiting)] : [], desk: desk, tier: tier)
    }

    @Test func desksTakeTurnsWithinATier() {
        let groups = needsMeOrder([
            item("p1", .project), item("p2", .project), item("p3", .project),
            item("r1", .review), item("s1", .solo), item("w", .solo, .waiting),
        ])
        #expect(groups.map(\.tier) == [.now, .waiting])
        #expect(groups[0].items.map(\.id) == ["p1", "s1", "r1", "p2", "p3"])
    }

    @Test func waitingAgentLeadsItsDesk() {
        let groups = needsMeOrder([item("p1", .project), item("p2", .project, waiting: true)])
        #expect(groups[0].items.map(\.id) == ["p2", "p1"])
    }
}

private func wplan(_ id: String, repo: String = "o/app", _ rows: [PlanRow]) -> ProjectPlan {
    ProjectPlan(id: id, file: PlanFile(title: id, repo: repo, prs: rows))
}

/// Work items and their issues over several plans, plan PRs open when in `prs`.
private func issues(prs: [PullRequest], plans: [ProjectPlan], trees: [LocalProject] = []) -> ([WorkItem], [SyncIssue]) {
    let resolved = plans.map { plan in
        (plan: plan, items: resolvePlan(plan) { row in row.pr.flatMap { n in prs.first { $0.number == n } }.map(PlanLive.open) })
    }
    let items = workItems(prs: prs, plans: resolved, worktrees: trees, sessions: [], now: Date())
    return (items, syncIssues(items: items, plans: plans))
}

@Suite struct OutOfSyncTests {
    @Test func prWithoutTicketOnlyInReposThatUseThem() {
        let plan = wplan("A", [wrow("x", ticket: "RVR-1")])
        let (_, found) = issues(prs: [
            wpr(1), wpr(2, relations: [.reviewDirect]), wpr(3, repo: "o/other"),
            wpr(4, repo: "o/x", branch: "me/rvr-5-y"), wpr(5, repo: "o/x"),
        ], plans: [plan])
        #expect(found.filter { $0.kind == .noTicket }.map(\.subject) == ["github:o/app#1", "github:o/x#5"])
        #expect(found.first?.steps.map(\.action) == [.addToPlan(plan: "A", pr: "github:o/app#1", ticket: nil)])
        #expect(found.first?.disagree == [.ticket])
    }

    @Test func rowWithoutTicketOrPROncePastToDo() {
        let plan = wplan("A", [wrow("a", status: .draft), wrow("b"), wrow("c", ticket: "RVR-1", status: .draft)])
        let (_, found) = issues(prs: [], plans: [plan])
        #expect(found.map(\.id) == ["rowWithoutTicket|A#a"])
        #expect(found[0].steps.map(\.action) == [.askTicket(plan: "A", row: "a")])
    }

    @Test func rowTicketDiffersFromThePRsOrBelongsToAnotherPlan() {
        let a = wplan("A", [wrow("x", pr: 5, ticket: "RVR-1"), wrow("y", pr: 6), wrow("w", pr: 7, ticket: "RVR-7")])
        let b = wplan("B", [wrow("z", ticket: "ONB-2")])
        let (items, found) = issues(prs: [wpr(5, title: "feat(RVR-9): x"), wpr(6, branch: "me/onb-2-y"),
                                          wpr(7, title: "feat(rvr-7): w")], plans: [a, b])
        #expect(found.map(\.kind) == [.ticketMismatch, .otherPlan])
        #expect(found[0].steps.map(\.action) == [
            .setTicket(plan: "A", row: "x", ticket: "RVR-9"),
            .copyRename("gh pr edit 5 -R o/app --title 'feat(RVR-1): x'"),
        ])
        #expect(found[1].steps.map(\.action) == [.setTicket(plan: "A", row: "y", ticket: "ONB-2")])
        let x = items.first { $0.id == "A#x" }!
        #expect(linkMarks(x, disagree: disagreements(found)[x.id] ?? []) == [.disagree, .disagree, .present, .missing, .missing])
    }

    @Test func twoPRsForOneTicketCountTheRowsOwnPR() {
        let plan = wplan("A", [wrow("x", pr: 5, ticket: "RVR-3")])
        let (_, found) = issues(prs: [wpr(5), wpr(6, branch: "me/rvr-3-more")], plans: [plan])
        #expect(found.map(\.id) == ["duplicateTicket|RVR-3"])
        #expect(found[0].items == ["A#x", "github:o/app#6"])
        #expect(found[0].steps.map(\.action) == [
            .linkPR(plan: "A", row: "x", pr: 6), .addToPlan(plan: "A", pr: "github:o/app#6", ticket: "RVR-3"),
        ])
    }

    @Test func branchWithoutPROutsideThePlan() {
        let plan = wplan("A", [wrow("x", ticket: "RVR-3")])
        let (_, found) = issues(prs: [], plans: [plan],
                                trees: [wtree("/w/a", branch: "me/new"), wtree("/w/b", branch: "me/rvr-3-start"),
                                        wtree("/w/c", branch: "me/rvr-9-other")])
        #expect(found.map(\.id) == ["branchWithoutPR|/w/a"])
        #expect(found[0].steps.map(\.action) == [.openPR(repo: "o/app", branch: "me/new", base: "main")])
    }

    @Test func ignoringIsPerCaseAndSubject() {
        let issue = { (kind: SyncKind) in SyncIssue(kind: kind, subject: "s", items: [], disagree: [], detail: "", steps: []) }
        let split = partitionIgnored([issue(.noTicket), issue(.duplicateTicket)], ignored: ["noTicket|s"])
        #expect(split.shown.map(\.kind) == [.duplicateTicket])
        #expect(split.ignored.map(\.kind) == [.noTicket])
    }

    @Test func newPRURLPerProvider() {
        #expect(newPRURL(repo: "o/app", branch: "me/x", base: "main", gitlabHost: nil)?.absoluteString
                == "https://github.com/o/app/compare/main...me/x?expand=1")
        #expect(newPRURL(repo: "g/p", branch: "me/x", base: "dev", gitlabHost: "https://gl.example/")?.absoluteString
                == "https://gl.example/g/p/-/merge_requests/new?merge_request%5Bsource_branch%5D=me/x&merge_request%5Btarget_branch%5D=dev")
    }
}

@Suite struct PlanRowWriterTests {
    @Test func setsFieldsOnOneRowAndKeepsTheRest() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID()).plan.json")
        try Data(#"{"custom":1,"prs":[{"id":"x","extra":true},{"id":"y","ticket":"OLD-1"}]}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try updateRow("y", inPlanAt: url.path, set: ["ticket": "RVR-2", "pr": 7]))
        #expect(try !updateRow("nope", inPlanAt: url.path, set: ["pr": 1]))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(json["custom"] as? Int == 1)
        let prs = json["prs"] as! [[String: Any]]
        #expect(prs[0].count == 2 && prs[0]["extra"] as? Bool == true)
        #expect(prs[1]["id"] as? String == "y" && prs[1]["ticket"] as? String == "RVR-2" && prs[1]["pr"] as? Int == 7)
    }
}
