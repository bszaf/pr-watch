import Foundation

/// The latest hook event of one Claude Code session, left by the `pr-watch-hook` helper in
/// `state/<session>.json` for the app to read.
public struct HookRecord: Codable, Equatable, Sendable {
    public var t: Int64              // ms since 1970, when the hook ran
    public var event: String         // hook_event_name
    public var kind: String?         // Notification's notification_type
    public var message: String?
    public var cwd: String?
    public var mode: String?         // permission_mode
    public var prCreated: Bool?

    public init(t: Int64, event: String, kind: String? = nil, message: String? = nil, cwd: String? = nil,
                mode: String? = nil, prCreated: Bool? = nil) {
        self.t = t; self.event = event; self.kind = kind; self.message = message
        self.cwd = cwd; self.mode = mode; self.prCreated = prCreated
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(t) / 1000) }

    /// Notifications that say where the session stands; the rest (auth, quota, plugins) don't.
    public static let stateNotifications: Set<String> = [
        "permission_prompt", "idle_prompt", "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog",
    ]

    /// Only the latest record is kept, so one that says nothing about the session's state
    /// must not replace one that does.
    public var movesState: Bool { event != "Notification" || kind.map(Self.stateNotifications.contains) == true }
}

/// What the app hands the helper to inject into sessions: worktree path → status text.
public struct HookContext: Codable, Equatable, Sendable {
    public var paths: [String: String]
    public init(paths: [String: String]) { self.paths = paths }
}

public enum HookPaths {
    public static var base: URL {
        let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/PRWatch/agent-hooks")
    }
    public static func state(_ base: URL) -> URL { base.appendingPathComponent("state") }
    public static func injected(_ base: URL) -> URL { base.appendingPathComponent("injected") }
    public static func context(_ base: URL) -> URL { base.appendingPathComponent("context.json") }
}

public enum HookHandler {
    /// Events whose stdout Claude Code adds to the session's context.
    public static let contextEvents: Set<String> = ["SessionStart", "UserPromptSubmit"]

    /// Record one hook invocation and return what to print on stdout (nil = nothing).
    /// Never throws: a hook that fails must not disturb the session.
    public static func handle(_ input: Data, base: URL, now: Date) -> Data? {
        guard let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let event = json["hook_event_name"] as? String,
              let sid = (json["session_id"] as? String).flatMap(safeId) else { return nil }
        let cwd = json["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        var record = HookRecord(t: Int64(now.timeIntervalSince1970 * 1000), event: event,
                                kind: json["notification_type"] as? String,
                                message: json["message"] as? String, cwd: cwd,
                                mode: json["permission_mode"] as? String)
        if event == "PostToolUse", json["tool_name"] as? String == "Bash",
           let command = (json["tool_input"] as? [String: Any])?["command"] as? String,
           command.contains("gh pr create") {
            record.prCreated = true
        }
        if record.movesState { write(record, session: sid, base: base) }

        guard contextEvents.contains(event),
              let data = try? Data(contentsOf: HookPaths.context(base)),
              let ctx = try? JSONDecoder().decode(HookContext.self, from: data),
              let text = lookup(ctx.paths, cwd: cwd) else { return nil }
        let marker = HookPaths.injected(base).appendingPathComponent(sid)
        // A prompt only gets the status when it changed since the session last saw it.
        if event == "UserPromptSubmit", (try? String(contentsOf: marker, encoding: .utf8)) == text { return nil }
        try? FileManager.default.createDirectory(at: HookPaths.injected(base), withIntermediateDirectories: true)
        try? text.write(to: marker, atomically: true, encoding: .utf8)
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": event, "additionalContext": text]]
        return try? JSONSerialization.data(withJSONObject: out)
    }

    /// Async hooks can finish out of order, so an older event never replaces a newer one.
    /// Written by rename, which is also what wakes the app's directory watcher.
    static func write(_ record: HookRecord, session: String, base: URL) {
        let dir = HookPaths.state(base)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent(session + ".json")
        if let old = try? JSONDecoder().decode(HookRecord.self, from: Data(contentsOf: dst)), old.t > record.t { return }
        guard let data = try? JSONEncoder().encode(record) else { return }
        let tmp = dir.appendingPathComponent(".\(session).\(getpid()).tmp")
        guard (try? data.write(to: tmp)) != nil else { return }
        if rename(tmp.path, dst.path) != 0 { try? FileManager.default.removeItem(at: tmp) }
    }

    /// The text for the deepest registered path that is `cwd` or contains it.
    public static func lookup(_ paths: [String: String], cwd: String) -> String? {
        var dir = cwd.count > 1 && cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        while true {
            if let text = paths[dir] { return text }
            guard let slash = dir.lastIndex(of: "/"), dir != "/" else { return nil }
            dir = slash == dir.startIndex ? "/" : String(dir[..<slash])
        }
    }

    /// Session ids name files; anything but a plain token is refused.
    public static func safeId(_ s: String) -> String? {
        !s.isEmpty && s.count <= 128 && s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) ? s : nil
    }
}
