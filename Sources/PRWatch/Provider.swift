import Foundation

/// A code-hosting provider. The app fetches from every enabled provider concurrently
/// and merges the results into one set of `PullRequest`s.
enum Provider: String, Codable, Sendable, CaseIterable, Identifiable {
    case github
    case gitlab

    var id: String { rawValue }
    var label: String { self == .github ? "GitHub" : "GitLab" }
    var cliName: String { self == .github ? "gh" : "glab" }
    var keychainAccount: String { self == .github ? "github-pat" : "gitlab-pat" }
}

/// Where a provider's token came from — used for the Preferences status line.
enum TokenSource: Sendable {
    case keychain     // pasted PAT
    case cli          // gh / glab
    case env          // GITHUB_TOKEN / GITLAB_TOKEN
    case none
}

struct ResolvedToken: Sendable {
    let token: String
    let source: TokenSource
}

/// A provider's current auth/fetch state, surfaced in Preferences.
struct ProviderStatus: Sendable, Equatable {
    var enabled: Bool
    var source: TokenSource
    var user: String?
    var error: String?

    /// e.g. "gh — user:bszaf", "PAT — user:bszaf", or "gitlab — no CLI".
    func summary(for provider: Provider) -> String {
        switch source {
        case .cli: return "\(provider.cliName) — user:\(user ?? "?")"
        case .keychain: return "PAT — user:\(user ?? "?")"
        case .env: return "env token — user:\(user ?? "?")"
        case .none: return "\(provider.rawValue) — no CLI"
        }
    }

    static func == (l: ProviderStatus, r: ProviderStatus) -> Bool {
        l.enabled == r.enabled && l.user == r.user && l.error == r.error
    }
}

/// Per-PR review/thread data — the expensive-to-fetch part, cached between polls.
struct ReviewInfo: Sendable, Equatable {
    var approvers: [String] = []
    var changeRequesters: [String] = []
    var commentedReviewers: [String] = []
    var unresolvedThreads: Int = 0
    var awaitingMyReply: Int = 0
}

/// Cached `ReviewInfo` keyed by the PR's `updatedAt`, so we only re-fetch when it changes.
struct CachedReview: Sendable {
    var updatedAt: String?
    var info: ReviewInfo
}

/// A failing PR's check list, valid while its `key` (head commit + per-state counts) holds.
struct CachedChecks: Sendable, Equatable {
    let key: String
    let checks: [CICheck]
    let complete: Bool
}

struct ProviderResult: Sendable {
    let prs: [PullRequest]
    let viewerLogin: String?
    let source: TokenSource
    var rateLimitRemaining: Int? = nil
    var rateLimitResetAt: Date? = nil
    var threadCache: [String: CachedReview]? = nil   // GitHub: updated per-PR review cache
    var checksCache: [String: CachedChecks]? = nil    // GitHub: per-PR check lists of failing PRs
    var closed: [ClosedPR] = []                       // previously seen PRs now merged/closed
    var unresolvedVanished: Set<String> = []          // vanished ids whose final state is unknown yet
    var planned: [PullRequest] = []                   // open plan PRs outside the watched set
    var planStates: [String: String] = [:]            // plan PR id → MERGED / CLOSED
}

/// A previously watched PR that left the open set because it was merged or closed.
struct ClosedPR: Sendable, Equatable {
    let id: String
    let repo: String
    let number: Int
    let title: String
    let url: String
    let author: String
    let merged: Bool
    let date: Date
}

/// Final-state fields fetched for a PR that vanished from the open set.
struct PRFinalState: Sendable, Equatable {
    let state: String      // OPEN / MERGED / CLOSED
    let mergedAt: String?
    let closedAt: String?
    let title: String
    let url: String
    let author: String?
}
