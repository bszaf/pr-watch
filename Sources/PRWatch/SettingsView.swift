import SwiftUI
import AppKit

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            SourcesSettings()
                .tabItem { Label("Sources", systemImage: "point.3.filled.connected.trianglepath.dotted") }
            ProjectsSettings()
                .tabItem { Label("Projects", systemImage: "folder") }
            AgentSettings()
                .tabItem { Label("Agents", systemImage: "sparkles") }
            NotificationSettings()
                .tabItem { Label("Notifications", systemImage: "bell") }
            ChecksSettings()
                .tabItem { Label("Checks", systemImage: "checklist") }
        }
        // Fixed size so the window doesn't resize when switching tabs.
        .frame(width: 480, height: 560)
    }
}

// MARK: - General (app behavior)

private struct GeneralSettings: View {
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(LinearStore.self) private var linear
    @State private var launchMsg = ""

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("Polling") {
                Picker("Check every", selection: $settings.pollInterval) {
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                }
                .onChange(of: settings.pollInterval) { store.restartTimer() }
                Text("Idle cadence — the app polls every 30s while CI is running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                    .onChange(of: settings.launchAtLogin) { _, on in
                        if on, !LaunchAgent.install() {
                            settings.launchAtLogin = false
                            launchMsg = "Run from the built .app bundle to enable launch at login."
                        } else if !on {
                            LaunchAgent.uninstall()
                        }
                    }
                if !launchMsg.isEmpty {
                    Text(launchMsg).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Developer") {
                Toggle("Demo mode", isOn: $settings.demoMode)
                    .onChange(of: settings.demoMode) {
                        // Reload the stores: demo → synthetic data; off → resume fetching.
                        Task { await store.refresh() }
                        Task { await projects.scan() }
                        Task { await linear.refresh() }
                    }
                Text("Fills every view with synthetic sample data rendered through the real views — a visual reference for reviewers. No network calls or notifications while on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sources (providers + what to watch)

private struct SourcesSettings: View {
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @State private var ghPAT = ""
    @State private var glPAT = ""
    @State private var newRepo = ""
    @State private var statusMsg = ""

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("GitHub") {
                Toggle("Watch GitHub", isOn: $settings.watchGitHub)
                    .onChange(of: settings.watchGitHub) { Task { await store.refresh() } }
                statusLine(.github)
                SecureField("Personal access token (blank = use gh CLI)", text: $ghPAT)
                    .textFieldStyle(.roundedBorder)
                tokenButtons(provider: .github, input: $ghPAT, blankHint: "gh login")
            }
            Section("GitLab") {
                Toggle("Watch GitLab", isOn: $settings.watchGitLab)
                    .onChange(of: settings.watchGitLab) { Task { await store.refresh() } }
                statusLine(.gitlab)
                TextField("Host", text: $settings.gitlabHost)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await store.refresh() } }
                SecureField("Personal access token (read_api; blank = use glab)", text: $glPAT)
                    .textFieldStyle(.roundedBorder)
                tokenButtons(provider: .gitlab, input: $glPAT, blankHint: "glab / no CLI")
            }
            LinearSettings()
            Section("Watch scope") {
                Toggle("PRs I authored", isOn: $settings.watchAuthored)
                    .onChange(of: settings.watchAuthored) { Task { await store.refresh() } }
                Toggle("PRs awaiting my review", isOn: $settings.watchReviewRequested)
                    .onChange(of: settings.watchReviewRequested) { Task { await store.refresh() } }
                Toggle("PRs that mention me", isOn: $settings.watchMentions)
                    .onChange(of: settings.watchMentions) { Task { await store.refresh() } }
                Text("Shown in Needs me, your projects, Solo work and Reviews. Individually-watched PRs live under Reviews → Mentions and watched.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Repositories") {
                Text("Limit PRs and agent sessions to these repos (owner/name). Empty = all repos.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(settings.repoFilters, id: \.self) { repo in
                    HStack {
                        Image(systemName: "shippingbox").foregroundStyle(.secondary)
                        Text(repo).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            settings.repoFilters.removeAll { $0 == repo }
                            Task { await store.refresh() }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Remove \(repo)").accessibilityLabel("Remove \(repo)")
                    }
                }
                HStack {
                    TextField("owner/name", text: $newRepo)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addRepo)
                    Button("Add", action: addRepo)
                        .disabled(newRepo.trimmingCharacters(in: .whitespaces).isEmpty)
                    if !repoSuggestions.isEmpty {
                        Menu {
                            ForEach(repoSuggestions, id: \.self) { repo in
                                Button(repo) { add(repo) }
                            }
                        } label: {
                            Image(systemName: "sparkles")
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Suggestions from local projects and open PRs")
                    }
                }
            }
            if !statusMsg.isEmpty {
                Section { Text(statusMsg).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func statusLine(_ provider: Provider) -> some View {
        let status = store.providerStatus[provider]
        VStack(alignment: .leading, spacing: 2) {
            Text("Using: \(status?.summary(for: provider) ?? "\(provider.rawValue) — not checked")")
                .font(.caption).foregroundStyle(.secondary)
            if let error = status?.error {
                Text(error).font(.caption2).foregroundStyle(.red).lineLimit(2)
            }
        }
    }

    private func tokenButtons(provider: Provider, input: Binding<String>, blankHint: String) -> some View {
        HStack {
            Button("Save token") {
                guard Keychain.setToken(input.wrappedValue.trimmingCharacters(in: .whitespaces),
                                        account: provider.keychainAccount) else {
                    flash("Couldn't save the \(provider.label) token to Keychain.")
                    return
                }
                invalidateTokenCache(provider)
                input.wrappedValue = ""
                flash("\(provider.label) token saved to Keychain.")
                Task { await store.refresh() }
            }
            .disabled(input.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Clear token") {
                Keychain.deleteToken(account: provider.keychainAccount)
                invalidateTokenCache(provider)
                flash("\(provider.label) token cleared — falling back to \(blankHint).")
                Task { await store.refresh() }
            }
            .disabled(Keychain.readToken(account: provider.keychainAccount) == nil)
        }
    }

    /// Tokens are cached across polls — a saved/cleared PAT must take effect immediately.
    private func invalidateTokenCache(_ provider: Provider) {
        switch provider {
        case .github: GitHubClient.invalidateTokenCache()
        case .gitlab: GitLabClient.invalidateTokenCache()
        }
    }

    /// Distinct repos seen locally or in open PRs, minus ones already filtered.
    private var repoSuggestions: [String] {
        let current = Set(store.settings.repoFilters)
        let fromPRs = store.pullRequests.map(\.repo)
        let fromProjects = projects.projects.compactMap(\.repo)
        return Array(Set(fromPRs + fromProjects).subtracting(current)).sorted()
    }

    private func add(_ repo: String) {
        guard !store.settings.repoFilters.contains(repo) else { return }
        store.settings.repoFilters.append(repo)
        Task { await store.refresh() }
    }

    private func addRepo() {
        let repo = newRepo.trimmingCharacters(in: .whitespaces)
        guard !repo.isEmpty else { return }
        add(repo)
        newRepo = ""
    }

    /// Show a status message that auto-clears (unless superseded).
    private func flash(_ message: String) {
        statusMsg = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if statusMsg == message { statusMsg = "" }
        }
    }
}

// MARK: - Linear

/// The personal API key, kept only in the Keychain.
struct LinearSettings: View {
    @Environment(PRStore.self) private var store
    @Environment(LinearStore.self) private var linear
    @State private var key = ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Section("Linear") {
            Text(linear.hasKey
                 ? "Using: Keychain key" + (linear.data.viewerName.map { " — \($0)" } ?? "")
                 : "No key — tickets come from names in plans, PR titles and branches only.")
                .font(.caption).foregroundStyle(.secondary)
            if linear.hasKey { LinearSyncLine() }
            SecureField("Personal API key", text: $key)
                .textFieldStyle(.roundedBorder)
                .disabled(store.settings.demoMode)
            HStack {
                Button("Save key") {
                    testResult = linear.save(key: key.trimmingCharacters(in: .whitespaces)) ? nil : "Couldn't save the key to the Keychain."
                    key = ""
                }
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(testing ? "Testing…" : "Test", action: test)
                    .disabled(testing || (key.isEmpty && !linear.hasKey) || store.settings.demoMode)
                Button("Remove") {
                    linear.removeKey()
                    testResult = nil
                }
                .disabled(!linear.hasKey || store.settings.demoMode)
            }
            if let testResult {
                Text(testResult).font(.caption).foregroundStyle(.secondary)
            }
            Text("Create a personal API key in Linear's settings. It stays in the macOS Keychain. Tickets are read every 3 minutes; Linear changes only when you click a Move action.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func test() {
        let typed = key.trimmingCharacters(in: .whitespaces)
        testing = true
        Task {
            do {
                testResult = "Signed in to Linear as \(try await linear.test(key: typed.isEmpty ? nil : typed))."
            } catch {
                testResult = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            testing = false
        }
    }
}

// MARK: - Projects (local projects feature)

private struct ProjectsSettings: View {
    @Environment(PRStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(PlanStore.self) private var plans

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("Project folders") {
                Text("Scanned for local git projects, shown under Solo work → Branches without a PR and on matching PRs.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(settings.scanRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(root).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            settings.scanRoots.removeAll { $0 == root }
                            Task { await projects.scan() }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Remove \(root)").accessibilityLabel("Remove folder")
                    }
                }
                Button("Add folder…", action: addFolder)
            }
            Section("Open projects in") {
                Picker("Terminal", selection: $settings.terminalApp) {
                    ForEach(TerminalApp.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if settings.terminalApp == TerminalApp.custom.rawValue {
                    TextField("Command ({path} = project path)", text: $settings.customTerminalCommand)
                        .textFieldStyle(.roundedBorder)
                    Text("Example: open -a Ghostty {path}. Add {command} to also run a command there (used by Send to agent).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Opening iTerm2/Terminal may prompt for Automation permission the first time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Project plans") {
                HStack {
                    TextField("Plan folder", text: $settings.planFolder).textFieldStyle(.roundedBorder)
                    Button("Choose…", action: choosePlanFolder)
                }
                .onChange(of: settings.planFolder) { plans.reload() }
                Text("Every *.plan.json file here is a project in the sidebar. PR Watch writes <name>.live.json next to it with each planned PR's GitHub state, for the PR map board.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Add my new PRs to their plan", isOn: $settings.planAutoAdd)
                Text("A PR of mine whose branch names a ticket the plan tracks (e.g. rvr-123) or matches the plan's branchPattern is appended to the plan file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func choosePlanFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.settings.planFolder = (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let settings = store.settings
        for url in panel.urls where !settings.scanRoots.contains(url.path) {
            settings.scanRoots.append(url.path)
        }
        Task { await projects.scan() }
    }
}

// MARK: - Agents

private struct AgentSettings: View {
    @Environment(PRStore.self) private var store
    @Environment(AgentStore.self) private var agents
    @State private var hooksInstalled = HookInstaller.isInstalled()
    @State private var hookError: String?

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("Claude Code sessions") {
                Toggle("Track Claude Code sessions", isOn: $settings.watchAgents)
                    .onChange(of: settings.watchAgents) { Task { await agents.scan() } }
                Text("Reads session transcripts in ~/.claude/projects (read-only) and shows them in Agents → Control center and on matching PRs.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Agent command", text: $settings.agentCommand)
                    .textFieldStyle(.roundedBorder)
                Text("Starts a new agent for \u{201C}Send to agent\u{201D} when no session is running; {prompt} is replaced with the task. A custom terminal command needs a {command} placeholder to run it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Start from ticket") {
                TextField("Worktree command", text: $settings.ticketStartCommand)
                    .textFieldStyle(.roundedBorder).font(.caption.monospaced())
                HStack {
                    Text("Runs in a checkout of the repo, then the agent command with the ticket as its task. {repo} (the checkout's path), {branch} (Linear's branch name), {ticket}, {title} and {url} are shell-quoted.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { settings.ticketStartCommand = AppSettings.defaultTicketStart }
                        .disabled(settings.ticketStartCommand == AppSettings.defaultTicketStart)
                }
            }
            Section("Claude Code hooks") {
                Toggle("Install PR Watch hooks", isOn: Binding(get: { hooksInstalled }, set: setHooks))
                    .disabled(HookInstaller.bundledHelper == nil && !hooksInstalled)
                Text("Adds PR Watch's entries to ~/.claude/settings.json (other hooks stay; the first install saves settings.json.pr-watch-backup). Sessions then report exactly when they wait for a permission, finish, or end, instead of being guessed from the transcript. Takes effect in sessions started afterwards.")
                    .font(.caption).foregroundStyle(.secondary)
                if let hookError {
                    Text(hookError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Tell sessions about their branch's PR", isOn: $settings.agentContext)
                    .disabled(!hooksInstalled)
                Text("At session start, and on a prompt when something changed, the agent is told its PR's CI, reviews, unresolved threads, conflicts and plan row.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func setHooks(_ on: Bool) {
        do {
            if on { try HookInstaller.install() } else { try HookInstaller.uninstall() }
            hookError = nil
        } catch {
            hookError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        hooksInstalled = HookInstaller.isInstalled()
    }
}

// MARK: - Notifications

private struct NotificationSettings: View {
    @Environment(PRStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("Notify me when") {
                Toggle("CI checks finish", isOn: $settings.notifyCI)
                Toggle("Review activity happens", isOn: $settings.notifyReview)
                Toggle("A merge conflict appears", isOn: $settings.notifyConflicts)
                Toggle("A comment awaits my reply", isOn: $settings.notifyComments)
                Toggle("A PR of mine is merged or closed", isOn: $settings.notifyMerged)
                Toggle("An AI agent finishes or may need me", isOn: $settings.notifyAgents)
                Toggle("A planned PR gets unblocked or ready to merge", isOn: $settings.notifyPlan)
                Toggle("A Linear ticket is assigned to me", isOn: $settings.notifyTicketAssigned)
                Toggle("One of my items gets out of sync", isOn: $settings.notifyOutOfSync)
            }
            Section("Test") {
                Button("Send test notification") {
                    Notifier.notify(title: "PR Watch — test", body: "Notifications are working ✅")
                }
                Text("Fires a banner right now to confirm delivery.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Checks

/// Per-repo check names whose failures don't count toward a PR's CI state.
private struct ChecksSettings: View {
    @Environment(PRStore.self) private var store
    @State private var newRepo = ""
    @State private var newCheck = ""

    var body: some View {
        let rules = store.settings.ignoredChecks
        Form {
            Section {
                Text("A failing ignored check doesn't turn a PR's CI red, mark it as needing an agent, or send CI notifications. It still blocks merging if the repo requires it. Ignore a check from the inspector's failing checks (\(Image(systemName: "eye.slash"))) or add it here. GitHub only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if rules.isEmpty {
                Section { Text("No ignored checks.").foregroundStyle(.secondary) }
            }
            ForEach(rules.keys.sorted(), id: \.self) { repo in
                Section {
                    ForEach(rules[repo] ?? [], id: \.self) { name in
                        HStack {
                            Image(systemName: "eye.slash").foregroundStyle(.secondary)
                            Text(name)
                            Spacer()
                            Button {
                                store.setCheck(name, ignored: false, in: repo)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Stop ignoring \(name) in \(repo)").accessibilityLabel("Stop ignoring \(name)")
                        }
                    }
                } header: {
                    Label(repo, systemImage: "shippingbox")
                }
            }
            Section("Ignore a check") {
                HStack {
                    TextField("owner/name", text: $newRepo).textFieldStyle(.roundedBorder)
                    suggestions(repoSuggestions, help: "Repos of watched PRs") { newRepo = $0 }
                }
                HStack {
                    TextField("check name", text: $newCheck).textFieldStyle(.roundedBorder).onSubmit(add)
                    suggestions(checkSuggestions, help: "Checks seen failing on this repo's PRs") { newCheck = $0 }
                    Button("Ignore", action: add)
                        .disabled(trimmed(newRepo).isEmpty || trimmed(newCheck).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func suggestions(_ items: [String], help: String, pick: @escaping (String) -> Void) -> some View {
        if !items.isEmpty {
            Menu {
                ForEach(items, id: \.self) { item in Button(item) { pick(item) } }
            } label: {
                Image(systemName: "sparkles")
            }
            .menuStyle(.borderlessButton).fixedSize().help(help)
        }
    }

    private var repoSuggestions: [String] {
        Array(Set(store.pullRequests.map(\.repo))).sorted()
    }

    private var checkSuggestions: [String] {
        let repo = trimmed(newRepo).lowercased()
        let ignored = store.settings.ignoredChecks(in: repo)
        let seen = store.pullRequests.filter { $0.repo.lowercased() == repo }.flatMap(\.checks)
            .filter { $0.state.isFailure }.map(\.name)
        return Array(Set(seen).subtracting(ignored)).sorted()
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private func add() {
        let repo = trimmed(newRepo), name = trimmed(newCheck)
        guard !repo.isEmpty, !name.isEmpty else { return }
        store.setCheck(name, ignored: true, in: repo)
        newCheck = ""
    }
}
