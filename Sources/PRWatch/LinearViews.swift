import SwiftUI

/// Linear's sync age, or its last error, in one quiet line.
struct LinearSyncLine: View {
    @Environment(LinearStore.self) private var linear

    var body: some View {
        Group {
            if let error = linear.error {
                Label("Linear: \(error)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).lineLimit(1)
                    .help(error + (linear.pausedUntil.map { " Retrying at \($0.formatted(date: .omitted, time: .shortened))." } ?? ""))
            } else if let last = linear.lastSync {
                (Text("Linear synced ") + Text(last, style: .relative) + Text(" ago")).lineLimit(1)
                    .help("Linear syncs every 3 minutes and on refresh")
            } else {
                Text("Linear syncing…")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

extension LinearIssue {
    var symbol: String {
        switch state.type {
        case "started": "circle.lefthalf.filled"
        case "completed": "checkmark.circle.fill"
        case "canceled", "duplicate": "xmark.circle"
        case "backlog", "triage": "circle.dotted"
        default: "circle"
        }
    }

    var color: Color {
        switch state.type {
        case "started": .yellow
        case "completed": .purple
        case "canceled", "duplicate": .secondary
        default: .secondary
        }
    }
}

@MainActor
enum TicketStarter {
    /// One checkout per repo to start in, preferring one on its default branch: the plan's repo
    /// when the item has one and it is checked out, else every repo found locally.
    static func checkouts(for item: WorkItem?, in projects: [LocalProject]) -> [LocalProject] {
        var byRepo: [String: LocalProject] = [:]
        for p in projects {
            guard let repo = p.repo?.lowercased() else { continue }
            if byRepo[repo] == nil || (p.branch == p.defaultBranch && byRepo[repo]?.branch != byRepo[repo]?.defaultBranch) {
                byRepo[repo] = p
            }
        }
        let planRepo = item.flatMap { i in i.planItem.flatMap { i.plan?.repo(of: $0.row) } ?? i.plan?.file.repo }?.lowercased()
        if let planRepo, let p = byRepo[planRepo] { return [p] }
        return byRepo.sorted { $0.key < $1.key }.map(\.value)
    }

    static func command(_ issue: LinearIssue, in checkout: LocalProject, settings: AppSettings) -> String {
        ticketStartCommand(template: settings.ticketStartCommand, repoPath: checkout.path, issue: issue,
                           agentCommand: settings.agentCommand)
    }

    static func start(_ issue: LinearIssue, in checkout: LocalProject, settings: AppSettings) {
        let line = command(issue, in: checkout, settings: settings)
        if !TerminalLauncher.open(path: checkout.path, settings: settings, command: line) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            Notifier.notify(title: "Start command copied", body: "Paste it into a terminal in \(checkout.path).")
        }
    }
}

/// "Start: worktree + agent": a terminal in a checkout of the repo runs the Settings → Agents
/// template, then the agent command with the ticket as its task.
struct StartTicketButton: View {
    let issue: LinearIssue
    let item: WorkItem?
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        let checkouts = TicketStarter.checkouts(for: item, in: projects.projects)
        let label = "Start: worktree + agent"
        Group {
            if checkouts.count > 1 {
                Menu {
                    ForEach(checkouts) { c in
                        Button(c.repo ?? c.name) { TicketStarter.start(issue, in: c, settings: store.settings) }
                            .help(TicketStarter.command(issue, in: c, settings: store.settings))
                    }
                } label: {
                    Text(label).font(.caption)
                }
                .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
                .help("Pick the repo; then runs: " + TicketStarter.command(issue, in: checkouts[0], settings: store.settings))
            } else {
                Button(label) { if let c = checkouts.first { TicketStarter.start(issue, in: c, settings: store.settings) } }
                    .help(checkouts.first.map { "Runs in \($0.path): " + TicketStarter.command(issue, in: $0, settings: store.settings) }
                          ?? "No checkout of a repo found in Settings → Projects → Project folders")
            }
        }
        .disabled(checkouts.isEmpty || store.settings.demoMode)
    }
}

/// The inspector's Ticket section: what Linear says, and the click-only actions.
struct TicketSection: View {
    let item: WorkItem
    let issue: LinearIssue
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(LinearStore.self) private var linear

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: issue.symbol).foregroundStyle(issue.color)
                Text(issue.title).lineLimit(2)
            }
            Text(verbatim: [issue.identifier, issue.state.name, issue.project?.name ?? "no project",
                            issue.assignee.map { item.assignedToMe ? "assigned to you" : "assigned to \($0.name)" } ?? "unassigned"]
                .joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack(spacing: 12) {
                Button("Open in Linear ↗") { if let url = URL(string: issue.url) { NSWorkspace.shared.open(url) } }
                if canStart { StartTicketButton(issue: issue, item: item) }
            }
            .buttonStyle(.link).font(.caption)
            if ["triage", "backlog", "unstarted"].contains(issue.state.type), let step = moveStep(issue, .start, linear: linear.data),
               case .moveTicket(let id, let state) = step.action {
                Button(step.label) { Task { await linear.move(issue: id, to: state) } }
                    .disabled(store.settings.demoMode)
                    .help(store.settings.demoMode ? "Demo mode doesn't write to Linear" : "Changes the ticket's state in Linear")
                    .buttonStyle(.link).font(.caption)
            }
            let checkouts = TicketStarter.checkouts(for: item, in: projects.projects)
            if canStart, let c = checkouts.first {
                Text(verbatim: (checkouts.count > 1 ? "Runs in the repo you pick, e.g. " : "Runs in ")
                     + "\((c.path as NSString).abbreviatingWithTildeInPath): " + TicketStarter.command(issue, in: c, settings: store.settings))
                    .font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(3).textSelection(.enabled)
            }
        }
    }

    private var canStart: Bool {
        issue.isOpen && item.pr == nil && item.worktree == nil && item.merged == nil && item.planItem?.row.pr == nil
    }
}
