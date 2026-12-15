import Foundation

/// Curated, synthetic fixtures used by **Demo mode** (Settings → General → Developer).
/// They are injected into the real stores so the app's *actual* views render them —
/// this is a living visual reference of every UX scenario, not a mock UI.
///
/// IMPORTANT: whenever a rendered scenario changes (a new status glyph, badge, relation,
/// activity kind, metadata row, …) update these fixtures so demo mode stays complete.
/// See AGENTS.md.
enum DemoData {
    // Synthetic "signed-in user"; PRs are routed to desks by their `relations`, not by author.
    static let viewer = "octocat"

    static var viewerLogins: [Provider: String] {
        [.github: viewer, .gitlab: viewer]
    }

    static var providerStatus: [Provider: ProviderStatus] {
        [
            .github: ProviderStatus(enabled: true, source: .cli, user: viewer, error: nil),
            .gitlab: ProviderStatus(enabled: true, source: .cli, user: viewer, error: nil),
        ]
    }

    // A demo worktree that correlates to a demo PR (repo + head branch match), so the
    // worktree/terminal chip shows on the PR row and the reverse PR chip shows on Projects.
    private static let app = "Acme/app"
    private static let altoBranch = "octocat/demo-mode-ui"
    private static var home: String { NSHomeDirectory() }

    static var projects: [LocalProject] {
        [
            LocalProject(id: "\(home)/projects/app", name: "app",
                         path: "\(home)/projects/app", branch: altoBranch, repo: app,
                         changedFiles: 3, lastCommit: minsAgo(12), defaultBranch: "main"),
            // Feature branch with work in progress but no PR yet — an agent is on it.
            LocalProject(id: "\(home)/projects/webapp-sdk", name: "webapp-sdk",
                         path: "\(home)/projects/webapp-sdk", branch: "octocat/analytics-sdk",
                         repo: "acme/webapp", changedFiles: 7, lastCommit: hoursAgo(2), defaultBranch: "main"),
            // A branch without a PR and no agent on it: ready to move.
            LocalProject(id: "\(home)/projects/app-notes", name: "app-notes",
                         path: "\(home)/projects/app-notes", branch: "octocat/release-notes", repo: app,
                         changedFiles: 2, lastCommit: hoursAgo(3), defaultBranch: "main"),
            LocalProject(id: "\(home)/projects/webapp", name: "webapp",
                         path: "\(home)/projects/webapp", branch: "main", repo: "acme/webapp"),
            LocalProject(id: "\(home)/projects/infra", name: "infra",
                         path: "\(home)/projects/infra", branch: "release/2.0", repo: "acme/infra"),
        ]
    }

    /// Applied on top of the user's own rules in demo mode, so the ignored-check state renders.
    static let ignoredChecks: [String: Set<String>] = ["acme/webapp": ["two-approvals"]]

    /// Regenerated each read so relative timestamps ("updated 5m ago") stay fresh.
    static var pullRequests: [PullRequest] { curated }

    static var activity: [ActivityEvent] { activityFeed }

    /// One session per agent state: matched to a PR by head branch, by a `pr-link`, and
    /// unmatched, with and without a running terminal — so every agent UI variant renders.
    static var agentSessions: [AgentSession] {
        [
            agent("demo-waiting", "Adaptive polling for in-flight CI", "app", branch: altoBranch,
                  repo: app, state: .waiting, minsAgo: 1, tty: "/dev/ttys004",
                  hook: "Claude needs your permission to use Bash"),
            // Heuristic "may need you": no hook record, silent after a tool call.
            agent("demo-maybe", "Docs: clarify demo mode", "webapp-docs", branch: "octocat/docs-demo",
                  repo: "acme/webapp", state: .waiting, minsAgo: 2),
            agent("demo-idle", "Fix GitLab token refresh review comments", "app-token-refresh",
                  branch: "octocat/gitlab-token", repo: app, state: .idle, minsAgo: 4,
                  links: [PRLink(repo: app, number: 1479, url: "https://github.com/\(app)/pull/1479")]),
            agent("demo-working", "Migrate analytics to the new SDK", "webapp-sdk",
                  branch: "octocat/analytics-sdk", repo: "acme/webapp", state: .working, minsAgo: 0),
            agent("demo-inactive", nil, "infra", branch: "release/2.0", repo: "acme/infra",
                  state: .inactive, minsAgo: 95),
            // Working on a plan row's PR, on a PR I was mentioned on, and on nothing the app tracks.
            agent("demo-grouping", "Group notifications by PR", "app-grouping", branch: "octocat/notif-grouping",
                  repo: app, state: .working, minsAgo: 0),
            agent("demo-review", "Summarise the analytics SDK migration", "webapp-review",
                  branch: "judy/analytics-sdk", repo: "acme/webapp", state: .working, minsAgo: 3),
            agent("demo-designer", "UX proposals, round 2", "design-notes", branch: "main", repo: "acme/docs",
                  state: .working, minsAgo: 1),
        ]
    }

    private static func agent(_ id: String, _ title: String?, _ folder: String, branch: String,
                              repo: String, state: AgentState, minsAgo n: Int,
                              links: [PRLink] = [], tty: String? = nil, hook: String? = nil) -> AgentSession {
        AgentSession(id: id, title: title, lastPrompt: "Address the review comments and push",
                     cwd: "\(home)/projects/\(folder)", branch: branch, repo: repo, prLinks: links,
                     lastActivity: minsAgo(n), state: state, exact: hook != nil, waitingReason: hook, tty: tty)
    }

    // MARK: - Project plan (every status, readiness, lane, dep kind and live state)

    static var plan: ProjectPlan {
        func row(_ id: String, _ label: String, _ title: String, lane: String, order: Double, deps: [String] = [],
                 soft: [String]? = nil, pr: Int? = nil, repo: String? = nil, ticket: String? = nil,
                 status: PlanStatus, note: String? = nil, scope: String? = nil, size: String? = nil,
                 next: Bool? = nil) -> PlanRow {
            PlanRow(id: id, label: label, title: title, lane: lane, order: order, deps: deps, soft: soft, pr: pr,
                    repo: repo, ticket: ticket, status: status.rawValue, note: note, scope: scope, size: size, next: next)
        }
        return ProjectPlan(id: "demo/notifications.plan.json", file: PlanFile(
            version: 1, title: "Notifications revamp", summary: "Demo plan · launch in lanes Core–UI",
            repo: app, boardUrl: "https://claude.ai", linearWorkspace: "acme", linearProject: "Notifications revamp", branchPattern: nil,
            requiredApprovals: 2, updatedAt: nil,
            lanes: [PlanLane(id: "core", name: "Core"), PlanLane(id: "ui", name: "UI"),
                    PlanLane(id: "infra", name: "Infra"), PlanLane(id: "post", name: "Post-launch")],
            blocked: ["Grouping copy waits on Design."],
            defaults: ["Decided: one flag for the whole revamp."],
            prs: [
                row("c1", "1", "Notification model", lane: "core", order: 1, pr: 1472, ticket: "ACME-101", status: .done),
                row("c2", "2", "Spike: polling via webhooks", lane: "core", order: 2, deps: ["c1"], pr: 1470,
                    ticket: "ACME-102", status: .review, note: "closed; replaced by 3"),
                row("c3", "3", "Adaptive polling cadence", lane: "core", order: 3, deps: ["c1"], pr: 1481,
                    ticket: "ACME-103", status: .review, note: "approved, CI green", scope: "Poll every 30s while CI runs.",
                    size: "~250", next: true),
                row("c4", "4", "Token refresh", lane: "core", order: 4, deps: ["c1"], pr: 1479, ticket: "ACME-104",
                    status: .review, note: "CI red; reply to carol"),
                row("u1", "5", "Grouping settings UI", lane: "ui", order: 1, deps: ["c3"], pr: 1490, ticket: "ACME-105",
                    status: .waitingForReview, note: "ready once 3 merges"),
                row("u2", "6", "Notification grouping", lane: "ui", order: 2, deps: ["c1"], soft: ["c4"], pr: 1483,
                    ticket: "ACME-106", status: .draft),
                row("u3", "7", "Grouping onboarding", lane: "ui", order: 3, deps: ["u1"], ticket: "ACME-107", status: .todo,
                    note: "copy waits on Design"),
                // No PR in the plan; bob's PR carries its ticket, so his review request lists here.
                row("u4", "8", "Digest preview", lane: "ui", order: 4, ticket: "ACME-110", status: .todo),
                // Started without a ticket → Out of sync.
                row("u5", "9", "Unsubscribe link", lane: "ui", order: 5, status: .draft, note: "spiked locally"),
                row("i1", "Cache", "Cache tier for digests", lane: "infra", order: 1, pr: 77, repo: "acme/infra",
                    ticket: "ACME-108", status: .review),
                row("p1", "Digest", "Daily digest email", lane: "post", order: 1, deps: ["c1"], ticket: "ACME-109",
                    status: .todo, note: "after launch"),
            ]))
    }

    /// A second project, so a PR can carry a ticket of another plan than its row's.
    static var onboardingPlan: ProjectPlan {
        ProjectPlan(id: "demo/onboarding.plan.json", file: PlanFile(
            version: 1, title: "Onboarding", summary: "Demo plan · first-run flow", repo: app, boardUrl: nil,
            linearWorkspace: "acme", branchPattern: nil, requiredApprovals: 1, updatedAt: nil,
            lanes: [PlanLane(id: "flow", name: "Flow")], blocked: nil, defaults: nil,
            prs: [
                PlanRow(id: "o1", label: "1", title: "Welcome screen", lane: "flow", order: 1, ticket: "ONB-201",
                        status: PlanStatus.todo.rawValue),
                PlanRow(id: "o2", label: "2", title: "Invite teammates", lane: "flow", order: 2, deps: ["o1"],
                        ticket: "ONB-202", status: PlanStatus.todo.rawValue),
            ]))
    }

    static var plans: [ProjectPlan] { [plan, onboardingPlan] }

    /// Plan PRs outside the watched set: a draft of mine and someone else's infra PR.
    static var plannedPRs: [PullRequest] {
        [
            // Its branch names ONB-201 of the onboarding plan, not row 5's ACME-105 → Out of sync.
            pr(.github, app, 1490, "Grouping settings UI", head: "octocat/onb-201-grouping-ui", base: "main",
               draft: true, ci: .success, decision: .reviewRequired, relations: [.planned],
               additions: 180, deletions: 12, labels: [], comments: 0, updated: minsAgo(30)),
            pr(.github, "acme/infra", 77, "Cache tier for digests", author: "frank", head: "frank/cache",
               base: "main", ci: .pending, decision: .approved, approvers: ["erin"], relations: [.planned],
               additions: 90, deletions: 4, labels: [], comments: 1, updated: hoursAgo(1)),
        ]
    }

    static var planFinal: [String: String] { ["acme/app#1472": "MERGED", "acme/app#1470": "CLOSED"] }

    // MARK: - Linear (a key present; every ticket state the join and Out of sync read)

    static var linear: LinearData {
        let me = LinearIssue.Ref(id: "user-octocat", name: "Octo Cat")
        let project = LinearIssue.Ref(id: "project-notifications", name: "Notifications revamp")
        func issue(_ id: String, _ title: String, _ state: String, project: LinearIssue.Ref? = project,
                   assignee: LinearIssue.Ref? = me) -> LinearIssue {
            let team = String(id.prefix { $0 != "-" })
            let type = states(team).first { $0.name == state }!.type
            return LinearIssue(id: "issue-\(id.lowercased())", identifier: id, title: title,
                               url: "https://linear.app/acme/issue/\(id)",
                               branchName: "octocat/\(id.lowercased())-\(title.lowercased().split { !$0.isLetter }.joined(separator: "-"))",
                               state: .init(name: state, type: type), team: .init(key: team), project: project, assignee: assignee)
        }
        let issues = [
            // Merged row 1, ticket still in progress → Move to Done.
            issue("ACME-101", "Notification model", "In Progress"),
            // Row 2 still open in the plan, ticket canceled.
            issue("ACME-102", "Spike: polling via webhooks", "Canceled"),
            // Row 3's PR is ready for review, its ticket isn't In Review yet.
            issue("ACME-103", "Adaptive polling cadence", "In Progress"),
            issue("ACME-104", "Token refresh", "In Review"),
            issue("ACME-105", "Grouping settings UI", "In Progress"),
            issue("ACME-106", "Notification grouping", "In Progress"),
            issue("ACME-107", "Grouping onboarding", "Todo"),
            // frank's open PR, its ticket canceled.
            issue("ACME-108", "Cache tier for digests", "Canceled", assignee: .init(id: "user-frank", name: "frank")),
            issue("ACME-109", "Daily digest email", "Backlog", assignee: nil),
            issue("ACME-110", "Digest preview", "In Review", assignee: .init(id: "user-bob", name: "bob")),
            // Solo tickets: started with no branch, and one to start.
            issue("ACME-120", "On-call: webhook retries dropping", "In Progress", project: nil),
            issue("ACME-121", "Flaky deploy alert", "Todo", project: nil),
            // In the plan's Linear project, not in the plan.
            issue("ACME-122", "Upload size limit copy", "Todo", assignee: nil),
            // erin's PR for it asks me for a review: listed under the project.
            issue("ACME-123", "Digest throttling", "In Review", assignee: .init(id: "user-erin", name: "erin")),
            issue("ONB-201", "Welcome screen", "Todo"),
            issue("ONB-202", "Invite teammates", "Todo"),
        ]
        return LinearData(viewerId: me.id, viewerName: me.name,
                          issues: Dictionary(issues.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a }),
                          states: ["ACME": states("ACME"), "ONB": states("ONB")])
    }

    private static func states(_ team: String) -> [LinearState] {
        [("Triage", "triage"), ("Backlog", "backlog"), ("Todo", "unstarted"), ("In Progress", "started"),
         ("In Review", "started"), ("Done", "completed"), ("Canceled", "canceled"), ("Duplicate", "duplicate")]
            .enumerated().map { LinearState(id: "\(team.lowercased())-\($0.offset)", name: $0.element.0, type: $0.element.1,
                                            position: Double($0.offset)) }
    }

    // MARK: - Curated PR set (spans every desk and status combination)

    private static var curated: [PullRequest] {
        [
            // ── Mine (authored) ────────────────────────────────────────────────────
            // CI success + approved → green ✅; correlates to the demo worktree.
            pr(.github, app, 1481, "Add adaptive polling cadence for in-flight CI",
               head: altoBranch, base: "main",
               ci: .success, decision: .approved, approvers: ["alice", "bob"],
               relations: [.authored, .planned],
               additions: 214, deletions: 37,
               labels: ["enhancement", "backend"], comments: 5, updated: minsAgo(6)),

            // CI failure + changes requested → red; unresolved threads incl. some awaiting
            // my reply → orange thread badge.
            pr(.github, app, 1479, "Refactor GitLab token refresh",
               head: "octocat/glab-refresh", base: "main",
               ci: .failure, decision: .changesRequested, changeRequesters: ["carol"],
               relations: [.authored],
               additions: 88, deletions: 120, labels: ["bug"], comments: 12, updated: minsAgo(41),
               unresolvedThreads: 3, awaitingMyReply: 2,
               checks: [
                   CICheck(name: "test (ubuntu-latest)", state: .failure, summary: "3 tests failed",
                           url: "https://github.com/\(app)/actions"),
                   CICheck(name: "two-approvals", state: .failure, summary: "Needs approvals from 2 engineers.",
                           url: "https://github.com/\(app)/actions"),
                   CICheck(name: "build", state: .success),
               ], checksComplete: false),

            // CI still pending + review required + pending reviewers; a Draft PR. Its title's
            // ticket differs from row 6's → Out of sync, with a rename command.
            pr(.github, app, 1483, "WIP: notification grouping (ACME-116)",
               head: "octocat/notif-grouping", base: "main", draft: true,
               ci: .pending, decision: .reviewRequired,
               pendingReviewers: ["dave", "review-team"],
               relations: [.authored, .planned],
               additions: 12, deletions: 0, labels: ["do-not-merge"], comments: 0, updated: minsAgo(2)),

            // GitLab (ref renders as !123): CI error + merge conflict + approved.
            pr(.gitlab, "acme/webapp", 302, "Bump image pipeline to node 20",
               head: "octocat/node-20", base: "main",
               ci: .error, decision: .approved, approvers: ["erin"],
               mergeable: .conflicting, relations: [.authored],
               additions: 6, deletions: 6, labels: ["ci"], comments: 3, updated: hoursAgo(2)),

            // No CI on the PR (nil) + no reviews yet → "No CI checks" + "No reviews yet".
            pr(.github, "acme/webapp", 77, "Docs: clarify demo mode",
               head: "octocat/docs-demo", base: "main",
               ci: nil, decision: nil,
               relations: [.authored],
               additions: 40, deletions: 2, labels: [], comments: 0, updated: hoursAgo(5)),

            // Second PR for row 4's ticket: in the project, but not one of its rows.
            pr(.github, app, 1492, "feat(ACME-104): retry token refresh on 401",
               head: "octocat/acme-104-retry", base: "main",
               ci: .success, decision: .reviewRequired, pendingReviewers: ["carol"],
               relations: [.authored],
               additions: 34, deletions: 5, labels: [], comments: 0, updated: minsAgo(50)),

            // No ticket in a repo whose PRs use them → Out of sync, with Add to plan.
            pr(.github, app, 1497, "Tidy notification copy",
               head: "octocat/notif-copy", base: "main",
               ci: .success, decision: .reviewRequired, pendingReviewers: ["alice"],
               relations: [.authored],
               additions: 22, deletions: 19, labels: [], comments: 0, updated: hoursAgo(4)),

            // CI expected (queued, not yet started) → yellow clock.
            pr(.gitlab, "acme/infra", 58, "Add Terraform module for cache tier",
               head: "octocat/cache-tier", base: "main",
               ci: .expected, decision: .reviewRequired, pendingReviewers: ["frank"],
               relations: [.authored],
               additions: 301, deletions: 0, labels: ["infra"], comments: 1, updated: minsAgo(18)),

            // ── Review (requested from me) ─────────────────────────────────────────
            // Review requested from me individually ("review: you"): awaiting my review;
            // also carries a comment-only review + unresolved threads not awaiting my
            // reply → gray thread badge.
            pr(.github, "acme/webapp", 88, "Introduce feature flags service",
               author: "grace", head: "grace/feature-flags", base: "main",
               ci: .success, decision: .reviewRequired, pendingReviewers: [viewer, "heidi"],
               relations: [.reviewDirect],
               additions: 540, deletions: 22, labels: ["feature"], comments: 8, updated: minsAgo(25),
               commentedReviewers: ["heidi"], unresolvedThreads: 2),

            // Review requested on a PR carrying a plan ticket → listed under the project.
            pr(.github, app, 1495, "feat(ACME-110): [8] Digest preview",
               author: "bob", head: "bob/digest-preview", base: "main",
               ci: .success, decision: .reviewRequired, pendingReviewers: [viewer],
               relations: [.reviewDirect],
               additions: 140, deletions: 8, labels: [], comments: 1, updated: minsAgo(15)),

            // Its ticket is in the plan's Linear project, not in the plan → listed under the project.
            pr(.github, app, 1499, "feat(ACME-123): digest throttling",
               author: "erin", head: "erin/acme-123-digest-throttling", base: "main",
               ci: .success, decision: .reviewRequired, pendingReviewers: [viewer],
               relations: [.reviewDirect],
               additions: 64, deletions: 3, labels: [], comments: 0, updated: minsAgo(20)),

            // Review requested via a team I'm on ("review: team"); CI running.
            pr(.gitlab, "acme/infra", 61, "Rotate staging credentials",
               author: "ivan", head: "ivan/rotate-creds", base: "main",
               ci: .pending, decision: .reviewRequired, pendingReviewers: ["backend-team"],
               relations: [.reviewTeam],
               additions: 15, deletions: 15, labels: ["security"], comments: 2, updated: minsAgo(9)),

            // ── Mentions and watched ───────────────────────────────────────────────
            // I was @-mentioned ("mentioned"): approved + green.
            pr(.github, "acme/webapp", 91, "Migrate analytics to new SDK",
               author: "judy", head: "judy/analytics-sdk", base: "develop",
               ci: .failure, decision: .approved, approvers: ["mallory"],
               relations: [.mentioned],
               additions: 120, deletions: 90, labels: ["analytics"], comments: 4, updated: hoursAgo(1),
               // Red only because of `two-approvals`, which `ignoredChecks` discounts → green.
               checks: [
                   CICheck(name: "two-approvals", state: .failure, summary: "Needs approvals from 2 engineers."),
                   CICheck(name: "build", state: .success),
               ]),

            // Individually watched ("watching"): CI failed.
            pr(.gitlab, "acme/infra", 44, "Investigate flaky deploy job",
               author: "oscar", head: "oscar/flaky-deploy", base: "main",
               ci: .failure, decision: nil,
               relations: [.watched],
               additions: 3, deletions: 1, labels: ["flaky", "ci"], comments: 17, updated: hoursAgo(3)),
        ]
    }

    // MARK: - Activity feed (one entry per ActivityKind)

    private static var activityFeed: [ActivityEvent] {
        [
            ev(minsAgo(3), .github, app, 1476, "Cache viewer login across polls", .merged, mine: true),
            ev(minsAgo(6), .github, app, 1481, "Add adaptive polling cadence for in-flight CI", .ciPassed),
            ev(minsAgo(20), .github, "acme/webapp", 91, "Migrate analytics to new SDK", .approved),
            ev(minsAgo(35), .github, app, 1479, "Refactor GitLab token refresh", .commentAwaitingReply),
            ev(minsAgo(41), .github, app, 1479, "Refactor GitLab token refresh", .ciFailed),
            ev(minsAgo(50), .github, app, 1479, "Refactor GitLab token refresh", .changesRequested),
            ev(hoursAgo(1), .github, "acme/webapp", 88, "Introduce feature flags service", .reviewRequested),
            ev(hoursAgo(2), .gitlab, "acme/webapp", 302, "Bump image pipeline to node 20", .conflict),
            ev(hoursAgo(3), .github, app, 1470, "Spike: polling via webhooks", .closed, mine: true),
        ]
    }

    // MARK: - Factories

    private static func pr(
        _ provider: Provider, _ repo: String, _ number: Int, _ title: String,
        author: String? = nil, head: String, base: String, draft: Bool = false,
        ci: CheckState?, decision: ReviewDecision?,
        approvers: [String] = [], changeRequesters: [String] = [], pendingReviewers: [String] = [],
        mergeable: Mergeable = .mergeable, relations: Set<PRRelation>,
        additions: Int, deletions: Int, labels: [String], comments: Int, updated: String,
        commentedReviewers: [String] = [], unresolvedThreads: Int = 0, awaitingMyReply: Int = 0,
        checks: [CICheck] = [], checksComplete: Bool = true
    ) -> PullRequest {
        let prefix = provider == .gitlab ? "!" : "#"
        var pr = PullRequest(
            id: "\(provider.rawValue):\(repo)\(prefix)\(number)",
            provider: provider, number: number, title: title,
            url: demoURL(provider, repo, number),
            isDraft: draft, repo: repo,
            author: author ?? (relations.contains(.authored) ? viewer : "contributor"),
            headBranch: head, reviewDecision: decision, mergeable: mergeable, ciState: ci,
            approvers: approvers, changeRequesters: changeRequesters, pendingReviewers: pendingReviewers,
            baseBranch: base, additions: additions, deletions: deletions,
            labels: labels, comments: comments, updatedAt: updated,
            commentedReviewers: commentedReviewers, unresolvedThreads: unresolvedThreads,
            awaitingMyReply: awaitingMyReply, relations: relations)
        pr.checks = checks
        pr.checksComplete = checksComplete
        return pr
    }

    private static func ev(
        _ date: Date, _ provider: Provider, _ repo: String, _ number: Int,
        _ title: String, _ kind: ActivityKind, mine: Bool? = nil
    ) -> ActivityEvent {
        let ref = provider == .gitlab ? "!\(number)" : "#\(number)"
        return ActivityEvent(
            date: date, prId: "\(provider.rawValue):\(repo)\(ref)", repo: repo,
            number: number, ref: ref, title: title, url: demoURL(provider, repo, number), kind: kind, mine: mine)
    }

    private static func demoURL(_ provider: Provider, _ repo: String, _ number: Int) -> String {
        provider == .gitlab
            ? "https://gitlab.com/\(repo)/-/merge_requests/\(number)"
            : "https://github.com/\(repo)/pull/\(number)"
    }

    // ISO8601 timestamp `n` minutes/hours in the past (for the "updated …" metadata line).
    private static func minsAgo(_ n: Int) -> String { iso(Date().addingTimeInterval(TimeInterval(-n * 60))) }
    private static func hoursAgo(_ n: Int) -> String { iso(Date().addingTimeInterval(TimeInterval(-n * 3600))) }
    private static func minsAgo(_ n: Int) -> Date { Date().addingTimeInterval(TimeInterval(-n * 60)) }
    private static func hoursAgo(_ n: Int) -> Date { Date().addingTimeInterval(TimeInterval(-n * 3600)) }
    private static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}
