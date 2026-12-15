import Testing
import Foundation
@testable import PRWatch

private func gpr(_ number: Int, repo: String = "o/app", branch: String = "me/x", draft: Bool = false,
                 ci: CheckState? = .success, review: ReviewDecision? = nil, approvers: [String] = []) -> PullRequest {
    var p = PullRequest(
        id: "github:\(repo)#\(number)", provider: .github, number: number, title: "PR \(number)",
        url: "https://github.com/\(repo)/pull/\(number)", isDraft: draft, repo: repo, author: "me",
        headBranch: branch, reviewDecision: review, mergeable: .mergeable, ciState: ci,
        approvers: approvers, changeRequesters: [], pendingReviewers: ["rev"], baseBranch: "main",
        additions: nil, deletions: nil, labels: [], comments: nil, updatedAt: nil)
    p.relations = [.authored]
    return p
}

private func row(_ id: String, lane: String = "a", order: Double = 0, deps: [String] = [], soft: [String]? = nil,
                 pr: Int? = nil, repo: String? = nil, ticket: String? = nil, status: PlanStatus = .todo) -> PlanRow {
    PlanRow(id: id, label: id.uppercased(), title: "Row \(id)", lane: lane, order: order, deps: deps, soft: soft,
            pr: pr, repo: repo, ticket: ticket, status: status.rawValue)
}

private func plan(_ rows: [PlanRow], lanes: [String] = ["a", "b"], pattern: String? = nil) -> ProjectPlan {
    ProjectPlan(id: "/tmp/x/demo.plan.json", file: PlanFile(
        title: "Demo", repo: "o/app", branchPattern: pattern, requiredApprovals: 2,
        lanes: lanes.map { PlanLane(id: $0, name: $0.uppercased()) }, prs: rows))
}

@Suite struct PlanStatusTests {
    @Test func liveStateOverridesThePlanLikeTheBoard() {
        #expect(resolvedStatus(.review, live: .merged) == .done)
        #expect(resolvedStatus(.todo, live: .open(gpr(1))) == .review)
        #expect(resolvedStatus(.waitingForReview, live: .open(gpr(1, draft: true))) == .waitingForReview)
        #expect(resolvedStatus(.review, live: .open(gpr(1, draft: true))) == .draft)
        #expect(resolvedStatus(.review, live: .closed) == .review)
        #expect(resolvedStatus(.draft, live: nil) == .draft)
    }

    @Test func unknownStatusReadsAsToDo() throws {
        let json = #"{"prs":[{"id":"x","status":"SOMETHING"},{"id":"y"}]}"#
        let file = try JSONDecoder().decode(PlanFile.self, from: Data(json.utf8))
        #expect(file.prs.map(\.planStatus) == [.todo, .todo])
    }
}

@Suite struct ReadinessTests {
    private let p = plan([
        row("base", pr: 1, status: .done),
        row("merging", pr: 2, status: .review),          // merged on GitHub, plan not updated yet
        row("open", pr: 3, status: .review),             // still open
        row("waits", deps: ["base", "open"], pr: 4, status: .review),
        row("free", deps: ["base", "merging"], soft: ["open"], pr: 5, status: .review),
        row("green", deps: ["base"], pr: 6, status: .review),
        row("pending", deps: ["base"], pr: 7, status: .review),
        row("todo", deps: ["merging"]),
    ])

    private func live(_ r: PlanRow) -> PlanLive? {
        switch r.pr {
        case 2: .merged
        case 3, 4, 5: .open(gpr(r.pr!))
        case 6: .open(gpr(6, review: .approved))
        case 7: .open(gpr(7, ci: .pending, review: .approved))
        default: nil
        }
    }

    @Test func readinessFollowsMergedDeps() {
        let items = Dictionary(resolvePlan(p, live: live).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(items["base"]?.readiness == nil)
        #expect(items["merging"]?.readiness == nil)                 // merged live → done
        #expect(items["waits"]?.readiness == .blocked(["open"]))    // the merged dep isn't listed
        #expect(items["free"]?.readiness == .met)                   // soft deps never block
        #expect(items["green"]?.readiness == .merge)
        #expect(items["pending"]?.readiness == .met)                // approved but CI not green
        #expect(items["todo"]?.readiness == .start)
        #expect(items["green"]?.pr?.number == 6)
    }

    @Test func closedPRKeepsItsPlanStatusAndIsMarked() {
        let p = plan([row("x", pr: 9, status: .review)])
        let item = resolvePlan(p) { _ in .closed }[0]
        #expect(item.status == .review)
        #expect(item.closed)
        #expect(item.pr == nil)
    }
}

@Suite struct PlanLayoutTests {
    @Test func lanesAreRowsAndDepthIsColumns() {
        let p = plan([
            row("a1", lane: "a", order: 1),
            row("a2", lane: "a", order: 2, deps: ["a1"]),
            row("b1", lane: "b", order: 1, soft: ["a2"]),         // soft deps place too
            row("b2", lane: "b", order: 2, deps: ["a1"]),          // same depth as a2, own lane
            row("b3", lane: "b", order: 3, deps: ["a1"]),          // stacks under b2
            row("z1", lane: "zz", order: 1),                       // lane missing from the plan's list
        ])
        let l = layoutPlan(p)
        typealias L = PlanLayout
        let col = { (id: String) -> Int in Int(((l.positions[id]!.x - L.left) / (L.cardWidth + L.colGap)).rounded()) }
        let cols: [Int] = ["a1", "a2", "b1", "b2", "z1"].map(col)
        #expect(cols == [0, 1, 2, 1, 0])
        #expect(l.lanes.map(\.id) == ["a", "b", "zz"])
        #expect(l.lanes.map(\.name) == ["A", "B", "zz"])
        let b2 = Double(l.positions["b2"]!.y), b3 = Double(l.positions["b3"]!.y)
        #expect(b3 == b2 + L.cardHeight + L.rowGap)
        #expect(l.positions["b2"]!.y >= l.lanes[1].y)
        #expect(l.lanes[1].height == L.lanePad * 2 + 2 * L.cardHeight + L.rowGap)
        #expect(Double(l.size.width) == L.left + 3 * (L.cardWidth + L.colGap))
    }

    @Test func cycleInTheFileStillLaysOut() {
        let l = layoutPlan(plan([row("x", deps: ["y"]), row("y", deps: ["x"])]))
        #expect(l.positions.count == 2)
    }

    @Test func relatedIsHardDepsUpAndWaitersDown() {
        let rows = [
            row("root"), row("mid", deps: ["root"]), row("leaf", deps: ["mid"]),
            row("softOnly", soft: ["mid"]), row("sibling", deps: ["root"]), row("other"),
        ]
        #expect(relatedRows("mid", in: rows) == ["mid", "root", "leaf"])
    }
}

@Suite struct NewPlanRowTests {
    private let p = plan([
        row("x", lane: "b", order: 3, pr: 10, ticket: "RVR-28056"),
        row("y", lane: "a", order: 1, pr: 11, ticket: "RVR-100"),
    ])

    @Test func joinsByTrackedTicketIntoThatTicketsLane() {
        let rows = newPlanRows(p, mine: [gpr(20, branch: "me/rvr-28056-photo-id", draft: true)])
        #expect(rows == [PlanRow(id: "pr-20", label: "#20", title: "PR 20", lane: "b", order: 4, deps: [], pr: 20,
                                 repo: nil, ticket: "RVR-28056", status: "DRAFT",
                                 note: "added by PR Watch from me/rvr-28056-photo-id; set its lane and deps")])
    }

    @Test func ticketMustMatchWhole() {
        #expect(newPlanRows(p, mine: [gpr(20, branch: "me/rvr-2805-x"), gpr(21, branch: "me/rvr-280561")]).isEmpty)
        #expect(ticketsIn("me/rvr-28056-photo-id") == ["RVR-28056"])
        #expect(newPlanRows(p, mine: [gpr(22, branch: "me/xrvr-100-y")]).isEmpty)
    }

    @Test func skipsKnownPRsAndOtherRepos() {
        let rows = newPlanRows(p, mine: [gpr(10, branch: "me/rvr-28056-a"), gpr(30, repo: "o/other", branch: "me/rvr-28056-b")])
        #expect(rows.isEmpty)
    }

    @Test func branchPatternAddsToNewLane() {
        let p = plan([row("x", pr: 10)], pattern: "^me/biz-")
        let rows = newPlanRows(p, mine: [gpr(40, branch: "me/biz-hub"), gpr(41, branch: "me/other")])
        #expect(rows.map(\.pr) == [40])
        #expect(rows.first?.lane == "new")
        #expect(rows.first?.status == "REVIEW")
    }

    @Test func appendKeepsFieldsTheAppDoesntKnow() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID()).plan.json")
        try Data(#"{"title":"T","custom":{"k":1},"prs":[{"id":"x","extra":true}]}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try appendRows([row("n", pr: 5)], toPlanAt: url.path)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect((json["custom"] as? [String: Int]) == ["k": 1])
        let prs = json["prs"] as! [[String: Any]]
        #expect(prs.count == 2)
        #expect(prs[0]["extra"] as? Bool == true)
        #expect(prs[1]["id"] as? String == "n")
        #expect(prs[1]["pr"] as? Int == 5)
    }
}

@Suite struct BoardLiveTests {
    @Test func mapsGitHubStateToTheBoardsFields() {
        let p = plan([row("o", pr: 1), row("m", pr: 2), row("c", pr: 3), row("none")])
        let red = gpr(1, draft: true, ci: .failure, review: .changesRequested, approvers: ["a"])
        let out = boardLive(p) { r in
            switch r.pr { case 1: .open(red); case 2: .merged; case 3: .closed; default: nil }
        }
        #expect(out["1"] == BoardLive(state: "OPEN", draft: true, ci: "red", review: "CHANGES_REQUESTED",
                                     approvedBy: ["a"], changesBy: [], waiting: ["rev"]))
        #expect(out["2"]?.state == "MERGED")
        #expect(out["3"]?.state == "CLOSED")
        #expect(out.count == 3)
    }
}

@Suite struct PlanNotificationTests {
    private let p = plan([row("dep", pr: 1, status: .done), row("x", deps: ["dep"], pr: 2, status: .review), row("y", pr: 3)])

    private func items(_ approved: Bool) -> [PlanItem] {
        resolvePlan(p) { r in r.pr == 2 ? .open(gpr(2, review: approved ? .approved : nil)) : r.pr == 3 ? .open(gpr(3)) : nil }
    }

    @Test func unblockedAndReadyToMergeNotify() {
        let n = planNotifications(p, items: items(false), previous: ["x": "blocked", "y": "met"])
        #expect(n == [PendingNotification(title: "🔓 Unblocked — X Row x", body: "Demo · DEP merged")])
        let m = planNotifications(p, items: items(true), previous: ["x": "met", "y": "met"])
        #expect(m == [PendingNotification(title: "🚀 Ready to merge — X Row x", body: "Demo · approved, CI green")])
    }

    @Test func noBannerWithoutHistoryOrChange() {
        #expect(planNotifications(p, items: items(true), previous: [:]).isEmpty)
        #expect(planNotifications(p, items: items(true), previous: ["x": "merge"]).isEmpty)
        #expect(planNotifications(p, items: items(false), previous: ["x": "merge"]).isEmpty)
    }
}

@Suite struct PlanFetchDecodingTests {
    // `q<N>` blocks are plan PRs, `c<N>` watched ones; routing them wrong would make every plan
    // PR a watched PR under Mentions and watched.
    @Test func planBlocksAreSeparatedFromWatchedOnes() throws {
        let json = #"""
        {"data":{"viewer":{"login":"me"},
          "c0":{"pullRequest":{"number":1,"repository":{"nameWithOwner":"o/app"}}},
          "q0":{"pullRequest":{"number":2,"state":"MERGED","repository":{"nameWithOwner":"o/app"}}},
          "q1":{"pullRequest":null}}}
        """#
        let r = try JSONDecoder().decode(GraphQLResponse.self, from: Data(json.utf8))
        #expect(r.data?.custom.map(\.number) == [1])
        #expect(r.data?.planned.map(\.number) == [2])
        #expect(r.data?.planned.first?.state == "MERGED")
    }
}
