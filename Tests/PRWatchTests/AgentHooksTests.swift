import Testing
import Foundation
import HookKit
@testable import PRWatch

private func tempBase() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hooks-\(UUID())")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func input(_ fields: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": "s1", "cwd": "/w/app/sub"].merging(fields) { _, new in new })
}

private func state(_ base: URL) -> HookRecord? {
    try? JSONDecoder().decode(HookRecord.self, from: Data(contentsOf: HookPaths.state(base).appendingPathComponent("s1.json")))
}

private func context(_ out: Data?) -> String? {
    guard let out, let json = try? JSONSerialization.jsonObject(with: out) as? [String: Any],
          let h = json["hookSpecificOutput"] as? [String: Any] else { return nil }
    return h["additionalContext"] as? String
}

@Suite struct HookHandlerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func recordsTheLatestStateEvent() {
        let base = tempBase()
        _ = HookHandler.handle(input(["hook_event_name": "PermissionRequest", "permission_mode": "default"]), base: base, now: t0)
        #expect(state(base) == HookRecord(t: 1_000_000, event: "PermissionRequest", cwd: "/w/app/sub", mode: "default"))
        // An auth notification says nothing about the turn and must not hide the prompt.
        _ = HookHandler.handle(input(["hook_event_name": "Notification", "notification_type": "auth_success"]), base: base, now: t0 + 1)
        #expect(state(base)?.event == "PermissionRequest")
        _ = HookHandler.handle(input(["hook_event_name": "Notification", "notification_type": "permission_prompt",
                                      "message": "Claude needs your permission to use Bash"]), base: base, now: t0 + 2)
        #expect(state(base)?.kind == "permission_prompt")
        #expect(state(base)?.message == "Claude needs your permission to use Bash")
    }

    @Test func anOlderEventNeverReplacesANewerOne() {
        let base = tempBase()
        _ = HookHandler.handle(input(["hook_event_name": "Stop"]), base: base, now: t0 + 5)
        _ = HookHandler.handle(input(["hook_event_name": "PostToolUse", "tool_name": "Read"]), base: base, now: t0 + 4)
        #expect(state(base)?.event == "Stop")
    }

    @Test func flagsPRCreation() {
        let base = tempBase()
        _ = HookHandler.handle(input(["hook_event_name": "PostToolUse", "tool_name": "Bash",
                                      "tool_input": ["command": "gh pr create --draft --title x"]]), base: base, now: t0)
        #expect(state(base)?.prCreated == true)
        _ = HookHandler.handle(input(["hook_event_name": "PostToolUse", "tool_name": "Bash",
                                      "tool_input": ["command": "gh pr view 1"]]), base: base, now: t0 + 1)
        #expect(state(base)?.prCreated == nil)
    }

    @Test func refusesSessionIdsThatArentPlainTokens() {
        let base = tempBase()
        let data = try! JSONSerialization.data(withJSONObject: ["session_id": "../x", "hook_event_name": "Stop", "cwd": "/w"])
        #expect(HookHandler.handle(data, base: base, now: t0) == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: HookPaths.state(base).path)) ?? [] == [])
    }

    @Test func injectsContextAtStartAndOnPromptsOnlyWhenItChanged() throws {
        let base = tempBase()
        let write = { (text: String) in
            try JSONEncoder().encode(HookContext(paths: ["/w/app": text, "/w/ap": "decoy"])).write(to: HookPaths.context(base))
        }
        try write("CI failing")
        #expect(context(HookHandler.handle(input(["hook_event_name": "SessionStart"]), base: base, now: t0)) == "CI failing")
        #expect(HookHandler.handle(input(["hook_event_name": "UserPromptSubmit"]), base: base, now: t0 + 1) == nil)
        try write("CI passing")
        let out = HookHandler.handle(input(["hook_event_name": "UserPromptSubmit"]), base: base, now: t0 + 2)
        #expect(context(out) == "CI passing")
        let json = try JSONSerialization.jsonObject(with: out!) as! [String: Any]
        #expect((json["hookSpecificOutput"] as? [String: Any])?["hookEventName"] as? String == "UserPromptSubmit")
        #expect(context(HookHandler.handle(input(["hook_event_name": "SessionStart"]), base: base, now: t0 + 3)) == "CI passing")
        #expect(HookHandler.handle(input(["hook_event_name": "Stop"]), base: base, now: t0 + 4) == nil)
    }

    @Test func lookupTakesTheDeepestContainingPath() {
        let paths = ["/w": "root", "/w/app": "app", "/w/ap": "decoy"]
        #expect(HookHandler.lookup(paths, cwd: "/w/app/Sources/x") == "app")
        #expect(HookHandler.lookup(paths, cwd: "/w/app/") == "app")
        #expect(HookHandler.lookup(paths, cwd: "/w/apple") == "root")
        #expect(HookHandler.lookup(paths, cwd: "/elsewhere") == nil)
    }
}

@Suite struct HookInstallerTests {
    private let theirs: [String: Any] = [
        "model": "opus",
        "hooks": ["Stop": [["hooks": [["type": "command", "command": "afplay ding.aiff"]]]]],
    ]

    @Test func installAddsOursBesideTheirsOnce() {
        let once = HookInstaller.installing(theirs, command: "'/x/pr-watch-hook'")
        let twice = HookInstaller.installing(once, command: "'/x/pr-watch-hook'")
        let hooks = twice["hooks"] as! [String: [[String: Any]]]
        #expect(Set(hooks.keys) == Set(HookInstaller.events.map(\.name)))
        #expect(hooks["Stop"]?.count == 2)
        #expect(hooks.values.allSatisfy { $0.filter(HookInstaller.isOurs).count == 1 })
        #expect(twice["model"] as? String == "opus")
        #expect(HookInstaller.isInstalled(twice))
        #expect(!HookInstaller.isInstalled(theirs))
    }

    @Test func onlyContextEventsBlock() {
        let hooks = HookInstaller.installing([:], command: "x/pr-watch-hook")["hooks"] as! [String: [[String: Any]]]
        let async = { (e: String) in ((hooks[e]?.first?["hooks"] as? [[String: Any]])?.first?["async"] as? Bool) ?? false }
        #expect(!async("SessionStart") && !async("UserPromptSubmit"))
        #expect(async("Stop") && async("PermissionRequest") && async("Notification") && async("PostToolUse"))
    }

    @Test func uninstallLeavesTheirsExactly() throws {
        let removed = HookInstaller.removing(HookInstaller.installing(theirs, command: "pr-watch-hook"))
        let a = try JSONSerialization.data(withJSONObject: removed, options: .sortedKeys)
        let b = try JSONSerialization.data(withJSONObject: theirs, options: .sortedKeys)
        #expect(a == b)
        #expect(HookInstaller.removing(HookInstaller.installing([:], command: "pr-watch-hook"))["hooks"] == nil)
    }
}

@Suite struct HookAgentStateTests {
    let at = Date(timeIntervalSince1970: 10_000)
    private func rec(_ event: String, _ kind: String? = nil) -> HookRecord {
        HookRecord(t: 10_000_000, event: event, kind: kind)
    }

    @Test func eventsMapToStates() {
        #expect(agentState(hook: rec("PermissionRequest")) == .waiting)
        #expect(agentState(hook: rec("Notification", "permission_prompt")) == .waiting)
        #expect(agentState(hook: rec("Notification", "idle_prompt")) == .idle)
        #expect(agentState(hook: rec("Notification", "auth_success")) == nil)
        #expect(agentState(hook: rec("Stop")) == .idle)
        #expect(agentState(hook: rec("SessionEnd")) == .inactive)
        #expect(agentState(hook: rec("UserPromptSubmit")) == .working)
    }

    @Test func waitingIsExactUntilTheTranscriptMovesOn() {
        let r = combinedAgentState(hook: rec("PermissionRequest"), transcript: .working, transcriptModified: at + 1)
        #expect(r.state == .waiting && r.exact)
        // Approved and the tool ran: work goes on, and silence is no longer read as a prompt.
        let after = combinedAgentState(hook: rec("PermissionRequest"), transcript: .waiting, transcriptModified: at + 20)
        #expect(after.state == .working && !after.exact)
    }

    @Test func hooksReplaceTheSilenceHeuristic() {
        let r = combinedAgentState(hook: rec("UserPromptSubmit"), transcript: .waiting, transcriptModified: at + 60)
        #expect(r.state == .working)
        #expect(combinedAgentState(hook: nil, transcript: .waiting, transcriptModified: at).state == .waiting)
    }

    @Test func stopAndEndAreFinal() {
        #expect(combinedAgentState(hook: rec("Stop"), transcript: .idle, transcriptModified: at + 1) == (.idle, true))
        #expect(combinedAgentState(hook: rec("Stop"), transcript: .working, transcriptModified: at + 30) == (.working, false))
        #expect(combinedAgentState(hook: rec("SessionEnd"), transcript: .working, transcriptModified: at + 30) == (.inactive, true))
    }
}

@Suite struct AgentContextTests {
    @Test func tellsCIReviewsConflictsAndThePlanRow() {
        var pr = PullRequest(
            id: "github:o/app#12", provider: .github, number: 12, title: "Photo ID", url: "u", isDraft: false,
            repo: "o/app", author: "me", headBranch: "b", reviewDecision: .changesRequested, mergeable: .conflicting,
            ciState: .failure, approvers: ["ann"], changeRequesters: ["bob"], pendingReviewers: ["cy"],
            baseBranch: "master", additions: nil, deletions: nil, labels: [], comments: nil, updatedAt: nil,
            unresolvedThreads: 2, awaitingMyReply: 1)
        pr.checks = [CICheck(name: "lint", state: .failure), CICheck(name: "gate", state: .failure), CICheck(name: "ok", state: .success)]
        pr.ignoredFailures = [CICheck(name: "gate", state: .failure)]
        let plan = ProjectPlan(id: "/p/x.plan.json", file: PlanFile(title: "Biz", repo: "o/app", prs: [
            PlanRow(id: "d", label: "6.2", pr: 11, status: "REVIEW"),
            PlanRow(id: "x", label: "10.2", lane: "P", deps: ["d"], pr: 12, status: "REVIEW", note: "after 6.2"),
            PlanRow(id: "n", label: "11", deps: ["x"], status: "TODO"),
        ]))
        let items = resolvePlan(plan) { $0.pr == 12 ? .open(pr) : nil }
        let text = agentContextText(pr: pr, plan: plan, items: items)
        #expect(text == """
        PR Watch: status of this branch's pull request o/app#12 “Photo ID”.
        - Open, ready for review.
        - CI failing: lint.
        - Reviews: approved by ann; changes requested by bob; waiting on cy; 2 unresolved thread(s), 1 awaiting your reply.
        - Merge conflict with master.
        - Plan “Biz”, lane P, row 10.2: waits on 6.2 (#11, in review) to merge first.
        - Unblocks: 11.
        - Plan note: after 6.2
        """)
    }
}
