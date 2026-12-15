import Testing
import Foundation
@testable import PRWatch

private let me = LinearIssue.Ref(id: "u-me", name: "Me")
private let project = LinearIssue.Ref(id: "p-1", name: "Business Application")

private func lissue(_ id: String, _ state: String = "In Progress", project: LinearIssue.Ref? = nil,
                    assignee: LinearIssue.Ref? = me) -> LinearIssue {
    let type = lstates.first { $0.name == state }!.type
    return LinearIssue(id: "id-\(id)", identifier: id, title: "Title \(id)", url: "https://linear.app/a/issue/\(id)",
                       branchName: "me/\(id.lowercased())-title", state: .init(name: state, type: type),
                       team: .init(key: String(id.prefix { $0 != "-" })), project: project, assignee: assignee)
}

private let lstates = [("Todo", "unstarted"), ("In Progress", "started"), ("In Review", "started"),
                       ("Done", "completed"), ("Canceled", "canceled")]
    .enumerated().map { LinearState(id: "s\($0.offset)", name: $0.element.0, type: $0.element.1, position: Double($0.offset)) }

private func ldata(_ issues: [LinearIssue]) -> LinearData {
    LinearData(viewerId: me.id, viewerName: me.name,
               issues: Dictionary(issues.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a }), states: ["RVR": lstates])
}

private func lpr(_ number: Int, title: String = "x", branch: String = "me/x", relations: Set<PRRelation> = [.authored],
                 draft: Bool = false) -> PullRequest {
    var p = PullRequest(
        id: "github:o/app#\(number)", provider: .github, number: number, title: title, url: "https://example.com/\(number)",
        isDraft: draft, repo: "o/app", author: relations.contains(.authored) ? "me" : "bob", headBranch: branch,
        reviewDecision: nil, mergeable: .mergeable, ciState: .success, approvers: [], changeRequesters: [],
        pendingReviewers: [], baseBranch: "main", additions: nil, deletions: nil, labels: [], comments: nil, updatedAt: nil)
    p.relations = relations
    return p
}

private func lplan(_ rows: [PlanRow], linearProject: String? = "Business Application") -> ProjectPlan {
    ProjectPlan(id: "/p/ba.plan.json", file: PlanFile(title: "BA", repo: "o/app", linearProject: linearProject, prs: rows))
}

private func lrow(_ id: String, pr: Int? = nil, ticket: String?, status: PlanStatus = .todo) -> PlanRow {
    PlanRow(id: id, label: id, title: "Row \(id)", lane: "a", order: 0, deps: [], pr: pr, ticket: ticket, status: status.rawValue)
}

/// Items and cases with plan PRs open when in `prs`, merged when in `merged`.
private func run(prs: [PullRequest] = [], rows: [PlanRow] = [], issues: [LinearIssue], merged: [Int: Date] = [:],
                 trees: [LocalProject] = [], now: Date = Date()) -> ([WorkItem], [SyncIssue]) {
    let plan = lplan(rows)
    let resolved = resolvePlan(plan) { row in
        guard let n = row.pr else { return nil }
        if merged[n] != nil { return .merged }
        return prs.first { $0.number == n }.map(PlanLive.open)
    }
    let merges = merged.map { MergedPR(ref: "o/app#\($0.key)", title: "PR \($0.key)", date: $0.value) }
    let data = ldata(issues)
    let items = workItems(prs: prs, plans: rows.isEmpty ? [] : [(plan, resolved)], worktrees: trees, sessions: [],
                          now: now, linear: data, merged: merges)
    return (items, syncIssues(items: items, plans: rows.isEmpty ? [] : [plan], linear: data, now: now))
}

@Suite struct LinearAPITests {
    @Test func decodesTheMineResponseWithProjectIssuesMerged() throws {
        let json = #"""
        {"data":{"viewer":{"id":"u-me","name":"Me","assignedIssues":{"nodes":[
          {"id":"i1","identifier":"RVR-1","title":"Upload","url":"https://linear.app/a/issue/RVR-1","branchName":"me/rvr-1-upload",
           "state":{"name":"In Progress","type":"started"},"team":{"key":"RVR"},"project":null,"assignee":{"id":"u-me","name":"Me"}}]}},
         "teams":{"nodes":[{"key":"RVR","states":{"nodes":[{"id":"s1","name":"Done","type":"completed","position":4}]}}]},
         "projectIssues":{"nodes":[
          {"id":"i2","identifier":"RVR-2","title":"Copy","url":"https://linear.app/a/issue/RVR-2","branchName":"me/rvr-2-copy",
           "state":{"name":"Todo","type":"unstarted"},"team":{"key":"RVR"},"project":{"id":"p-1","name":"BA"},"assignee":null}]}}}
        """#
        let data = linearData(try decodeLinear(LinearMine.self, data: Data(json.utf8), status: 200, retryAfter: nil))
        #expect(data.viewerName == "Me" && data.viewerId == "u-me")
        #expect(data.issues.keys.sorted() == ["RVR-1", "RVR-2"])
        #expect(data.issues["RVR-1"]?.branchName == "me/rvr-1-upload" && data.issues["RVR-1"].map(data.isMine) == true)
        #expect(data.issues["RVR-2"]?.project?.name == "BA" && data.issues["RVR-2"]?.assignee == nil)
        #expect(data.states["RVR"] == [LinearState(id: "s1", name: "Done", type: "completed", position: 4)])
    }

    @Test func errorsMapToARateLimitOrTheirMessage() {
        let now = Date()
        let limited = Data(#"{"errors":[{"message":"Rate limit exceeded","extensions":{"code":"RATELIMITED"}}]}"#.utf8)
        #expect(throws: LinearError.rateLimited(now.addingTimeInterval(60))) {
            try decodeLinear(LinearLookup.self, data: limited, status: 429, retryAfter: "60", now: now)
        }
        let denied = Data(#"{"errors":[{"message":"Authentication required"}]}"#.utf8)
        #expect(throws: LinearError.http(400, "Authentication required")) {
            try decodeLinear(LinearLookup.self, data: denied, status: 400, retryAfter: nil)
        }
    }

    @Test func lookupFilterGroupsNumbersByTeam() {
        let filter = lookupFilter(["RVR-12", "onb-3", "RVR-7"]) as NSDictionary
        let expected: NSDictionary = ["or": [["team": ["key": ["eq": "RVR"]], "number": ["in": [12, 7]]],
                                             ["team": ["key": ["eq": "ONB"]], "number": ["in": [3]]]]]
        #expect(filter == expected)
    }

    @Test func lookupSkipsWhatLinearReturnedAndSettledMergedTickets() {
        let ids = lookupIds(live: ["RVR-1", "rvr-2"], merged: ["RVR-3", "RVR-4", "RVR-2"],
                            have: ["RVR-1": lissue("RVR-1")], cached: ["RVR-3": lissue("RVR-3", "Done"), "RVR-4": lissue("RVR-4")])
        #expect(ids == ["RVR-2", "RVR-4"])
    }
}

@Suite struct TicketActionTests {
    @Test func moveTargetsComeFromTheTeamsStatesByPosition() {
        let shuffled = [lstates[3], lstates[2], lstates[1], lstates[0], lstates[4]]
        #expect(targetState(.start, in: shuffled)?.name == "In Progress")
        #expect(targetState(.review, in: shuffled)?.name == "In Review")
        #expect(targetState(.done, in: shuffled)?.name == "Done")
        #expect(targetState(.review, in: [lstates[1]]) == nil)
    }

    @Test func startCommandQuotesEveryPlaceholder() {
        var issue = lissue("RVR-9")
        issue = LinearIssue(id: issue.id, identifier: issue.identifier, title: #"It's "done" {url}; rm -rf ~"#, url: issue.url,
                            branchName: issue.branchName, state: issue.state, team: issue.team, project: nil, assignee: nil)
        let line = ticketStartCommand(template: "git worktree add -b {branch} {repo}-{ticket} && echo {title}",
                                      repoPath: "/w/my app", issue: issue, agentCommand: "claude {prompt}")
        #expect(line.hasPrefix(#"git worktree add -b 'me/rvr-9-title' '/w/my app'-'RVR-9' && echo 'It'\''s "done" {url}; rm -rf ~' && claude 'Linear ticket RVR-9"#))
    }
}

@Suite struct LinearNotificationTests {
    @Test func nothingIsNewOnFirstSight() {
        let a = lissue("RVR-1"), b = lissue("RVR-2")
        #expect(newlyAssigned([a, b], previous: nil).isEmpty)
        #expect(newlyAssigned([a, b], previous: ["RVR-1"]) == [b])
        let issue = { (s: String) in SyncIssue(kind: .notInPlan, subject: s, items: [], disagree: [], detail: "", steps: []) }
        #expect(newSyncIssues([issue("x")], previous: nil).isEmpty)
        #expect(newSyncIssues([issue("x"), issue("y")], previous: ["notInPlan|x"]).map(\.subject) == ["y"])
    }
}

@Suite struct LinearJoinTests {
    @Test func reviewWhoseTicketIsInMyPlansProjectListsUnderIt() {
        let review = lpr(9, title: "feat(RVR-5): x", branch: "bob/rvr-5", relations: [.reviewDirect])
        let (items, _) = run(prs: [review], rows: [lrow("a", ticket: "RVR-1")],
                             issues: [lissue("RVR-1"), lissue("RVR-5", project: project, assignee: nil)])
        let item = items.first { $0.pr == review }
        #expect(item?.desk == .project && item?.plan?.id == "/p/ba.plan.json" && item?.issue?.identifier == "RVR-5")
    }

    @Test func linearTeamKeysReadTicketsInBranches() {
        let (items, _) = run(prs: [lpr(1, branch: "me/zz-4-thing")], issues: [lissue("ZZ-4", "Todo")])
        #expect(items.map(\.ticket) == ["ZZ-4"] && items.map(\.issue?.identifier) == ["ZZ-4"])
    }

    @Test func ticketsNothingCarriesAreItemsOfTheirOwn() {
        let (items, _) = run(issues: [lissue("RVR-1"), lissue("RVR-2", "Todo"), lissue("RVR-3", assignee: nil),
                                      lissue("RVR-4", "Done")])
        #expect(items.map(\.id) == ["linear:RVR-1", "linear:RVR-2"])
        #expect(items[0].desk == .solo && items[0].tier == .now && items[0].reasons == ["Assigned to you · In Progress · no branch yet"])
        #expect(items[1].tier == .ready && items[1].reasons == ["Assigned to you · Todo"])
    }
}

@Suite struct LinearOutOfSyncTests {
    @Test func mergedRowWithAnOpenTicketAfterTheGrace() {
        let now = Date()
        let rows = [lrow("a", pr: 5, ticket: "RVR-1", status: .done), lrow("b", pr: 6, ticket: "RVR-2", status: .done)]
        let (items, found) = run(rows: rows, issues: [lissue("RVR-1"), lissue("RVR-2")],
                                 merged: [5: now.addingTimeInterval(-3600), 6: now.addingTimeInterval(-60)], now: now)
        #expect(items.map(\.id) == ["/p/ba.plan.json#a", "/p/ba.plan.json#b"])
        #expect(items[0].tier == .now && items[0].reasons == ["PR merged, ticket still In Progress"])
        #expect(found.map(\.id) == ["mergedTicketOpen|RVR-1"])
        #expect(found[0].steps.first == SyncStep(label: "Move RVR-1 to Done", action: .moveTicket(issue: "id-RVR-1", state: "s3")))
    }

    @Test func closedTicketWhileThePROrRowIsOpen() {
        let (_, found) = run(prs: [lpr(5)], rows: [lrow("a", pr: 5, ticket: "RVR-1"), lrow("b", ticket: "RVR-2"),
                                                     lrow("c", ticket: "RVR-3")],
                             issues: [lissue("RVR-1", "Canceled"), lissue("RVR-2", "Done"), lissue("RVR-3", "Todo")])
        #expect(found.filter { $0.kind == .ticketClosed }.map(\.subject) == ["RVR-1", "RVR-2"])
        #expect(found.first?.steps.map(\.label) == ["Open RVR-1 ↗", "Open #5 ↗"])
    }

    @Test func startedTicketOfMineWithNothingCarryingIt() {
        let idle = LocalProject(id: "/w/b", name: "b", path: "/w/b", branch: "me/rvr-2-x", repo: "o/app", defaultBranch: "main")
        let (_, found) = run(issues: [lissue("RVR-1"), lissue("RVR-2"), lissue("RVR-3", "Todo")], trees: [idle])
        let started = found.filter { $0.kind == .startedNoBranch }
        #expect(started.map(\.subject) == ["RVR-1"])
        #expect(started.first?.steps.first?.action == .startTicket("RVR-1"))
    }

    @Test func projectTicketWithoutAPlanRow() {
        let (items, found) = run(prs: [lpr(4), lpr(5, branch: "me/rvr-3-x"), lpr(6, branch: "me/rvr-1-more")],
                                 rows: [lrow("a", pr: 4, ticket: "RVR-1"), lrow("b", pr: 5, ticket: nil)],
                                 issues: [lissue("RVR-1", "Todo", project: project), lissue("RVR-2", "Todo", project: project, assignee: nil),
                                          lissue("RVR-3", project: project)])
        let item = items.first { $0.ticket == "RVR-2" }
        #expect(item?.desk == .project && item?.planItem == nil)
        #expect(found.filter { $0.kind == .notInPlan }.map(\.steps) == [[
            SyncStep(label: "Add RVR-2 to BA", action: .addTicketToPlan(plan: "/p/ba.plan.json", ticket: "RVR-2")),
        ]])
    }

    @Test func readyPRWithTicketBeforeInReview() {
        let (_, found) = run(prs: [lpr(5, branch: "me/rvr-1-a"), lpr(6, branch: "me/rvr-2-b", draft: true),
                                   lpr(7, branch: "me/rvr-3-c")],
                             issues: [lissue("RVR-1"), lissue("RVR-2"), lissue("RVR-3", "In Review")])
        #expect(found.filter { $0.kind == .ticketBehind }.map(\.steps) == [[
            SyncStep(label: "Move RVR-1 to In Review", action: .moveTicket(issue: "id-RVR-1", state: "s2")),
        ]])
    }
}
