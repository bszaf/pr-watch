# PR Watch

[![Build & Release](https://github.com/bszaf/pr-watch/actions/workflows/release.yml/badge.svg)](https://github.com/bszaf/pr-watch/actions/workflows/release.yml)

A native macOS desktop app **and** menu-bar item that watches your **GitHub** pull requests
**and GitLab** merge requests — concurrently, merged into one view — posts a desktop banner
when something changes (CI finishes, a review lands, a branch develops a merge conflict), and
links each PR to its **local git worktree** so you can jump straight into a terminal.

Built with SwiftUI (`MenuBarExtra` + `WindowGroup`). No Xcode required — SwiftPM plus a
hand-assembled, ad-hoc-signed `.app` bundle (this machine is Command Line Tools only).

## Requirements

- **macOS 14+** on Apple Silicon.
- **Swift toolchain** — Xcode *or* just the Command Line Tools (`xcode-select --install`).
  No Xcode/`xcodebuild` needed; the build uses SwiftPM directly.
- **Provider auth** (at least one):
  - **GitHub** — the [`gh` CLI](https://cli.github.com) logged in (`gh auth login`), or a PAT.
  - **GitLab** — the [`glab` CLI](https://gitlab.com/gitlab-org/cli), or a PAT with `read_api`
    scope pasted in Settings (gitlab.com or a self-managed host).
  The app never stores a token on disk — it reuses `gh`/`glab`, or keeps a pasted PAT in the
  macOS Keychain (per provider).
- **Linear** (optional) — a personal API key in Settings → Sources, kept in the Keychain. Without
  one, tickets come from names alone (see *Linear*).

## How to start it

```sh
git clone <your-repo-url> pr-watch
cd pr-watch
./build.sh          # swift build -c release → assemble "PR Watch.app" → ad-hoc sign → open
```

`build.sh` compiles, assembles **`PR Watch.app`**, ad-hoc-signs it, and launches it. On
first launch macOS asks to allow notifications — **click Allow** (needed for clickable
banners; otherwise it falls back to a non-clickable banner).

You'll get:
- a **window** with a sidebar: *Needs me*, *Out of sync*, one entry per project plan, *Solo work*,
  *Reviews*, *Agents* and *History*, and an inspector for the selected item, and
- a **menu-bar item** (a ✓ checklist icon + the number of things that need you now; a ✋ hand
  while an AI agent may need you) with a quick dropdown: a one-line summary of today, what needs
  you now and what is ready to move (with *All / Project / Solo / Reviews* lenses), and the agents.

Daily use: just double-click **`PR Watch.app`** (or `open "PR Watch.app"`). To run it at
login, toggle **Settings → Launch at login**. Re-running `./build.sh` rebuilds and relaunches.

> Always launch the assembled bundle, not `swift run` — a bare SwiftPM binary won't
> activate as a GUI app (no window / menu-bar item).

## Test

```sh
./test.sh           # Swift Testing suite (wraps `swift test` with the CLT Testing framework + macro-plugin paths)
```

The pure notification-diff logic (`notifications(for:previous:triggers:)`) is unit-tested.

Every PR runs the **CI** workflow (warning-clean release build, tests, bundle assembly +
codesign/plist verification); pushes to `main` additionally rebuild and republish the
rolling [`latest` release](https://github.com/bszaf/pr-watch/releases/tag/latest)
(docs-only pushes skip it).

## How it works

- **Providers** — GitHub and GitLab are fetched **concurrently** each poll and merged into
  one list. Each is independently toggleable; per-provider token resolution is
  **Keychain PAT → CLI (`gh`/`glab`) → env var**. A provider with no credentials is simply
  "not configured" (no error), and one provider failing never blanks the other's results.
- **Fetch** —
  - *GitHub*: **two-phase**. Phase A is a cheap GraphQL `search` query every poll —
    authored / review-requested / mentioned PRs (+ any individually-watched PRs) — with
    just the light fields (identity, CI check rollup, review decision, mergeable). Phase B,
    the expensive reviews/threads query, only runs for PRs that are new, whose `updatedAt`
    moved, or that still have unresolved threads; everything else reuses the per-PR review
    cache. The same phase-B request also fetches the final state of PRs that dropped out of
    the open set since the last poll, to record them as merged or closed, and the individual
    checks of PRs whose CI is failing — only when their head commit or per-state check counts
    (from phase A) moved.
  - *GitLab*: GraphQL `currentUser.authoredMergeRequests` / `reviewRequestedMergeRequests`,
    mapping pipeline status → CI, `conflicts` → merge conflict, `approved` → review. Refs
    render as `!123` (GitLab) vs `#123` (GitHub).
- **Poll & diff** — `PRStore` polls on an **adaptive timer**, snapshots each PR's
  `(ci, review, mergeable)` state, and notifies only on a *transition* that matches an
  enabled trigger. The first fetch after launch never notifies (no spam for pre-existing
  state). A provider whose fetch fails keeps its last snapshot, so changes made while the
  app was off or offline still notify once it reconnects. `mergeable == UNKNOWN` (which GitHub computes asynchronously and flaps into) is
  treated as "no new info", so a `CONFLICTING→UNKNOWN→CONFLICTING` flap won't re-notify.
- **Adaptive polling** — polls every **30s while something is in flight** (a CI run is
  pending, or a change was seen in the last 2 min) and relaxes to your **configured idle
  interval** otherwise. Thanks to the phase-A/phase-B split, a steady-state poll costs
  only ~5 of GitHub's 5,000 rate-limit points/hour, so even the fast tier is a small
  fraction of the budget. The client reads the `x-ratelimit-*` response headers; once the
  remaining quota is low (or exhausted), GitHub polls are skipped — showing the last-known
  results plus a footer note — until the reset, while GitLab keeps polling normally.
- **Notify** — `UNUserNotifications` banners (clickable — opens the PR in your browser),
  with an `osascript` fallback if UN isn't authorized. Approval/changes banners name the
  reviewer (e.g. *"👍 Approved by @alice — app #123"*). A comment-awaiting-reply banner
  only fires for threads you're part of (your own PR, or a thread you opened) where the
  other side has the last word. *"🎉 Merged"* / *"🚫 Closed"* banners fire only for PRs you
  authored. Test button in Settings.

## Window

Everything is a **work item**: whatever exists of a Linear ticket, a plan row, a PR/MR, a local
branch and the agent sessions on it. A PR joins its plan row by `owner/repo#n`, or by the ticket id in its title
or branch (`feat(RVR-1): …`, `me/rvr-1-…`) when the row has no PR yet; a branch joins its PR by
repo + head branch. Ticket ids count only for team keys that a plan row or a conventional-commit
scope in a PR title uses, or that Linear reports, so `node-20` stays a branch name. Each item sits on one **desk** —
*Project* (a row of one of my plans, or a PR carrying a plan's ticket, someone else's review
included), *Solo* (my work outside any plan) or *Reviews* (other people's PRs) — and in one
**tier**:

- **Needs you now** — an agent waiting for you; a review requested from you or your team; my PR
  with failing CI, a merge conflict, changes requested, or threads awaiting my reply; a merged PR
  whose ticket is still open, or a ticket closed under my open PR or plan row; a ticket assigned to
  me and started with no branch yet.
- **Agents working** — an agent is running on it (it takes my PR's problems off *Needs you now*).
- **Ready to move** — my PR approved with green CI; a plan row ready to merge, that can go to
  master (deps merged, PR open) or can start (deps merged, no PR); a branch without a PR; a ticket
  assigned to me, not started.
- **Waiting on others** — everything else open: in review, CI running, blocked rows, mentions.

Every work-item row has the same layout: status glyphs, title, a ref line (plan label, ticket,
repo and number, author or branch), why it is listed, the **link strip**, and its actions. The
strip's five squares are the item's links: **T**icket, **P**lan row, **PR**, **W**orktree,
**A**gent. Filled is present, dashed is missing, orange means the sources disagree (see *Out of
sync*); hover a square for its value. Map cards carry a compact strip.

The sidebar (selection is remembered per window; **Go** menu: ⌘1 Needs me, ⌘2 Out of sync,
⌘3 first project, ⌘4 Solo work, ⌘5 Reviews, ⌘6 Control center, ⌘7 Activity):

- **Needs me** — the tiers, each row saying why it is there (*CI failed*, *Agent needs you: …*,
  *Review requested*, *Can go to master*…). **By desk** groups a tier by project, Solo and
  Reviews — *Needs you now* shows everything, the other tiers three rows per desk with *Show N
  more*; a desk heading opens that desk. **All** is one list in which the desks take turns, so the
  first screen holds every kind of work; an agent waiting on you leads its desk. The subtitle
  counts what needs you now, what is ready to move, and what merged today.
- **Out of sync** — where names, the plan files and local git disagree, each with what each side
  says and a one-click fix: my PR without a ticket id in a repo that uses tickets (a plan targets
  it, or another of my PRs there carries one) → *Add to plan* or *Not needed*; a plan row past
  *To do* with no ticket and no PR → *Set ticket*; a row whose ticket differs from the one in its
  PR's title or branch, or whose PR carries another plan's ticket → *Set the row's ticket*, or
  copy a `gh pr edit` rename command; two open PRs with one ticket → make one the row's PR, or add
  it as its own row; a branch with work, no ticket and no PR → *Open PR from branch* (the
  provider's new-PR page). With a Linear key, also: a merged PR whose ticket is still open (10
  minutes after the merge, Linear's own automation's grace) → *Move to Done*; a canceled or done
  ticket under an open PR or plan row → open both, the app doesn't choose; a ticket assigned to
  me and started that no branch, worktree or PR carries → *Start: worktree + agent*; an open
  ticket in a plan's Linear project with no row → *Add to plan*; my ready PR whose ticket sits
  before the team's In Review state → *Move to In Review*. Fixes that write say so in their label and write only that row's
  fields (or append a row), leaving the rest of the plan file as it was; nothing is written in
  demo mode. *Ignore* hides a case for that item until you un-ignore it under *Ignored (N)*.
- **Projects** — one entry per plan (see *Project plans*); its count is what needs you now in it.
  **Next up** lists the rows by readiness: *Ready to merge* (deps merged, approved, CI green),
  *Can go to master* (deps merged, PR open), *Can start* (deps merged, no PR yet), *Blocked*
  (waits on an unmerged dep), *Merged*, plus *Not in the plan* (PRs carrying one of its tickets
  that no row points at, and PRs and tickets of the plan's Linear project without a row). **Map** draws lanes × dependency depth with arrows, like the PR map
  board; hover a card to trace what it needs and unblocks, click it to inspect it; zoom
  with ⌘−/⌘+/⌘0, pinch, or *Fit*. **All rows** is every row in file order. Status chips on top
  filter all three. The toolbar opens the board and reveals the plan file; a file that fails to
  load shows as a warning row.
- **Solo work → PRs and tasks** — my PRs/MRs (matched against each provider's own viewer) outside
  every plan.
- **Solo work → Tickets** (with a Linear key) — open tickets assigned to me, outside every plan's
  Linear project, that no branch or PR carries yet: started ones need me, the rest can start.
- **Solo work → Branches without a PR** — local git projects/worktrees found under your
  configurable scan folders (Settings → Projects), rescanned every minute: feature branches with
  recent (7 days) or uncommitted work and no open PR, then the other local projects. Each shows
  branch, origin repo, last commit, uncommitted changes and the agent working in it; a branch
  without a PR can be handed to an agent ("finish the work and open a PR").
- **Reviews → Requested from me** — review requested from you, directly or via a team you're on,
  on PRs outside your plans (a PR whose Linear ticket is in a plan's Linear project lists under
  that project).
- **Reviews → Mentions and watched** — PRs that @-mention you, plus PRs you individually watch;
  add or remove watched PRs in the form on top.
- **Agents → Control center** — your Claude Code sessions from the last 24 hours, read-only from their
  transcripts in `~/.claude/projects` (no API calls; works without the hooks). Each shows its
  title, folder, branch, and state: **Working**, **May need you** (no output for 15s+ after a
  tool call — usually a permission prompt, sometimes a long command; never shown when
  permissions are bypassed), **Finished** (turn over — your move), or **Inactive** (silent
  mid-turn for a long time). A session is tied to a PR when it created/linked it or sits on
  its head branch; that PR's row gets an *agent* badge. With the **Claude Code hooks** installed
  (Settings → Agents) states come from the session itself: **Needs you** (a permission prompt or
  question, with its message), **Finished**, and ended sessions, instead of the silence heuristic. The **Repositories** filter applies
  here too (by the session folder's origin repo or a linked PR). The terminal button
  switches to the iTerm2/Terminal tab already running that `claude` process (matched by
  tty), or opens a new one in the session folder when none is running. Each process is tied
  to its own session via `~/.claude/sessions/<pid>.json`, so several sessions in one folder
  each get the right tab; a process without that file falls back to the newest session in
  its folder. Banners fire when an agent finishes
  or may need you. The transcript format is Claude Code's internal one, so states are a
  best-effort heuristic.
- **History → Activity** — a **Today** strip on top (my PRs merged/closed today, my open PRs with red
  CI / in review / approved, agents working / needing you), then a persisted history of
  every change (CI, reviews, conflicts, merged, closed) with
  timestamps (CI/conflict events when detected, review/comment events at the PR's update time); click a row to open the PR. Stored as a versioned, human-readable JSON file
  at `~/Library/Application Support/PRWatch/activity.json` (`{"version": 1, "events": […]}`)
  so the format can evolve without breaking old data. *Clear activity* is in the toolbar.

**Inspector** — click any row or map card to open it on the right (⌥⌘I or the toolbar button
toggles it): **Links** (ticket with its Linear state → the issue, or without a key → Linear when a
plan names the workspace, plan row with lane and
readiness → shows it in the map, PR with approvals → browser, worktree → terminal or Finder, agent
→ its terminal), the **agent** (state, whether a hook reported it or it was guessed, what it is
waiting for, *Go to terminal*, *Send to agent*), **failing checks** (GitHub; summary on hover, a
link to their run, and an eye button to ignore the check in that repo or undo it), the PR's
reviewers (approved / changes / **pending**), metadata (base branch, +/−, labels, updated,
comments) and matched worktree with Terminal/Finder/Send-to-agent, the plan row's size, scope and
note, and its **dependencies** (what it needs and unblocks; click one, or *Show in map*, to select
and center its card). Its Out of sync cases are listed with their fixes. With Linear, a **Ticket**
section shows the state, project and assignee, *Open in Linear*, *Start: worktree + agent* with the
command it will run, and *Move to <started state>* for a ticket not started yet.

**Send to agent** — on my PRs with red CI, a conflict, or review feedback, a ✈︎ button hands
the PR to an agent with a one-line task built from its state (e.g. *"CI is failing — find
the failing checks with `gh pr checks 12`…"*). If the PR's agent session is running in
iTerm2 and has finished its turn, the prompt is typed into it. A busy session (working or
maybe waiting for approval) is switched to with the prompt on the clipboard, since typing
could answer a permission prompt. Without a running session, a new agent starts in the PR's
worktree via the configurable agent command (`claude {prompt}`).

**PR ↔ project correlation** — matched on `owner/repo` + head branch. A PR with a local
worktree shows a terminal chip (opens the worktree); a local project's row shows a chip back to
its open PR.

The bottom of the sidebar shows the live poll countdown + refresh (or the rate-limit notice) and,
with a Linear key, Linear's sync age or last error; the toolbar holds **Settings**.

**Menu bar** — the dropdown lists the same work items: *Needs you* and *Ready* in Needs me's
order, narrowed by the *All / Project / Solo / Reviews* lens chips (each with its needs-you
count; the last one is remembered), then an *Out of sync* line with its count that opens that list,
and one line for the agents that opens the control center.
Clicking a row switches to a waiting agent's terminal, else opens the PR, the project, or the
branch's terminal.

## Project plans

A plan is `~/.claude/pr-maps/<name>.plan.json` (folder configurable): the PR map board's
`meta/board` fields plus its rows, so the `pr-map` skill writes the same data to both.

```json
{
  "version": 1, "title": "Business Application", "repo": "owner/repo",
  "boardUrl": "https://claude.ai/artifact/…", "linearWorkspace": "acme", "requiredApprovals": 2,
  "linearProject": "optional Linear project name or id",
  "branchPattern": "optional regex on head branches",
  "lanes": [{"id": "B", "name": "B · Business"}], "blocked": ["…"], "defaults": ["…"],
  "prs": [{"id": "p4-2", "label": "4.2", "title": "…", "lane": "B", "order": 3, "deps": ["p4-1"],
           "soft": [], "pr": 21688, "repo": "only when not the default", "ticket": "RVR-27335",
           "status": "TODO|DRAFT|WAITING_FOR_REVIEW|REVIEW|DONE", "note": "…", "scope": "…",
           "size": "…", "next": true}]
}
```

- **Live state** — plan PRs not marked `DONE` join the regular poll (phase A as extra
  `repository.pullRequest` blocks with their `state`, phase B for reviews), so a poll stays at two
  queries. A merged PR is remembered and never fetched again. GitHub's state overrides the plan's
  status the way the board does (merged → Merged, ready → In review, a draft stays Draft unless the
  plan says Waiting for your review).
- **`<name>.live.json`** — rewritten next to the plan whenever a planned PR's state changes, in the
  board's `live/prs` format, so the board can be fed without a separate GitHub poller.
- **New PRs** — a PR of mine whose head branch names a ticket the plan tracks (`…/rvr-123-…`) or
  matches `branchPattern` is appended to the plan file (lane of the ticket's row, else `new`).
- **Banners** — when a row gets unblocked, or becomes ready to merge.

## Linear

Optional. Settings → Sources → Linear takes a **personal API key**, stored only in the macOS
Keychain (*Test* shows whose key it is, *Remove* deletes it). Without a key nothing below happens
and tickets are read from names alone.

- **Read** — every 3 minutes and on refresh, independent of the GitHub poll, at most two GraphQL
  requests to `api.linear.app`: (a) me, my open assigned issues, the workflow states of the teams
  in use, and the open issues of every plan's `linearProject`; (b) one batched lookup (up to 100)
  of the ticket ids in plan rows, PR titles and branches that (a) didn't return, skipping merged
  rows whose ticket is already known closed. That is ~40 requests an hour against Linear's 2,500.
  Errors back off (3 → 30 minutes, a manual refresh retries); a rate limit (HTTP 429 /
  `RATELIMITED`, or few requests left) waits for its reset. Data stays in memory.
- **Joined** — the ticket link gets Linear's title, state, URL, project and assignee. Team keys
  Linear reports count as ticket ids. Open tickets assigned to me that nothing else carries are
  items of their own (*Solo work → Tickets*); open tickets of a plan's Linear project without a row
  list under the project as *not in plan*. A merged plan row stays a work item while its ticket is
  open.
- **Written, only on a click** — *Move <ticket> to <state>* (the team's real state, found by type:
  the first *started*, *completed*, or *started* named like review); *Add to plan* (appends a TODO
  row in lane `new`); *Start: worktree + agent* (opens a terminal in a checkout of the repo — the
  plan's, else one you pick — and runs Settings → Agents → *Start from ticket*, by default
  `git fetch origin && git worktree add -b {branch} {repo}-{ticket} origin/HEAD && cd {repo}-{ticket}`
  with Linear's branch name, then the agent command with the ticket as its task). Nothing moves on
  its own; linking a PR is left to Linear's own branch-name matching. Demo mode never writes.
- **Banners** — a ticket newly assigned to me, and a new Out of sync case on one of my items (not
  on first launch, and not for a case listed in the last day).

## Claude Code hooks

Settings → Agents → *Install PR Watch hooks* adds entries to `~/.claude/settings.json` (other
hooks are kept; the first install saves `settings.json.pr-watch-backup`) that run the
`pr-watch-hook` helper, copied from the app bundle to
`~/Library/Application Support/PRWatch/agent-hooks/bin`.

- **State** — `PermissionRequest`, `Notification`, `Stop`, `StopFailure`, `SessionEnd`,
  `UserPromptSubmit` and `PostToolUse` (all but the two context events run async) leave each
  session's latest event in `agent-hooks/state/<session>.json`; the app watches that folder.
- **Context** — on `SessionStart`, and on `UserPromptSubmit` when it changed, a session whose
  folder is a worktree with an open PR is told that PR's CI (failing checks), reviews, unresolved
  threads, conflicts and plan row (what it waits on, what it unblocks, the plan note). The app
  keeps `agent-hooks/context.json` current; the helper only reads it.
- **New PRs** — `gh pr create` in a session triggers an immediate poll.

## Settings

Native tabbed preferences:

- **General** — **idle** poll interval (30s / 1m / 2m / 5m; polls at 30s while CI is running —
  see Adaptive polling) and opt-in "Launch at login" (installs a launchd LaunchAgent).
- **Sources** — enable/disable **GitHub** and **GitLab**, each showing its active source
  (e.g. `Using: gh — user:bszaf` or `Using: gitlab — no CLI`), a Keychain PAT field, and (for
  GitLab) the host URL; **Linear** — the API key (Keychain) with *Test* and *Remove*, and the sync
  age or last error; **watch scope** (authored and/or review-requested and/or mentions);
  and **Repositories** — a list limiting which repos to watch, PRs and agent sessions alike (empty = all), with suggestions
  drawn from local projects and open PRs.
- **Projects** — folders to scan for local git projects, which **terminal** to open a
  project in (iTerm2 new tab / Terminal / custom `{path}` command, plus `{command}` to run
  Send-to-agent's command), and **Project plans** — the plan folder and whether my new PRs are
  added to their plan.
- **Agents** — toggle Claude Code session tracking, set the agent command and the *Start from
  ticket* worktree command (`{repo}`, `{branch}`, `{ticket}`, `{title}`, `{url}`), install the
  **Claude Code hooks**, and whether sessions are told their branch's PR status.
- **Notifications** — CI / review / merge-conflict / comment-awaiting-reply / merged-or-closed (my PRs) / AI-agent / plan (unblocked, ready to merge) / ticket assigned / out of sync trigger toggles +
  "Send test notification".
- **Checks** — per-repo **ignored checks** (GitHub). A failing ignored check (e.g. an
  approval gate that isn't a build) doesn't turn the PR's CI red, mark it for an agent, or
  send CI notifications; it still blocks merging if required. Add one by repo + check name,
  with suggestions from checks seen failing, or straight from the inspector.

Individually-watched PRs live in the window under **Reviews → Mentions and watched**.

## Layout

```
Package.swift              executable target, macOS 14, Swift 5 language mode
Sources/PRWatch/
  PRWatchApp.swift         @main: WindowGroup + MenuBarExtra + Settings; UN click handling
  ContentView.swift        window: sidebar, PR detail and checks, local projects, Activity, sidebar footer
  WorkItems.swift          work items: the join of PRs, plan rows, branches and sessions; desks, tiers, order
  NeedsMeView.swift        Needs me, the work-item row, the Go menu
  OutOfSync.swift          link strip marks, Out of sync cases and their fixes
  Inspector.swift          the inspector, the link strip, the Out of sync list and its actions
  Linear.swift             Linear model, GraphQL client, state targets, start-from-ticket command
  LinearStore.swift        @Observable Linear sync (own cadence, backoff); Out of sync banners
  LinearViews.swift        Linear sync line, ticket section, Start: worktree + agent
  MenuBarView.swift        menu-bar dropdown: needs-you/ready queue with lenses + refresh/window/settings/quit
  SettingsView.swift       tabbed prefs: General / Sources / Projects / Agents / Notifications / Checks
  PRStore.swift            @Observable @MainActor: concurrent multi-provider fetch + diff→notify
  Provider.swift           Provider enum, token source, per-provider status model
  GitHubClient.swift       GitHub token resolution + two-phase GraphQL (light list + targeted
                           review-thread fetch, with a per-PR review-thread cache)
  GitLabClient.swift       GitLab token resolution + GraphQL (currentUser MRs) → shared model
  LocalProjects.swift      local git-project scanner + store (branches, PR correlation)
  AgentSessions.swift      Claude Code transcript parsing, state heuristic, incremental scanner
  AgentStore.swift         @Observable live agent sessions + state-change notifications
  AgentsView.swift         control center, agent state icon/badge
  AgentHandoff.swift       Send to agent: prompt from PR state, handoff plan, delivery
  AgentHooks.swift         hook install/uninstall, hook state → agent state, session context export
  ProjectPlan.swift        plan file model, live status, readiness, map layout, new-PR rows, live.json
  PlanStore.swift          @Observable plans from the plan folder; live.json, auto-add, plan banners
  PlansView.swift          a project: readiness list, zoomable dependency map, all rows
  DailyProgress.swift      Today's tally (Activity strip, menu-bar summary)
  TerminalLauncher.swift   open a project in iTerm2 / Terminal / a custom command
  NotificationRules.swift  pure transition→activity/notification logic (unit-tested)
  Activity.swift           ActivityEvent + ActivityKind + versioned file store
  Notifier.swift           UNUserNotifications (clickable) + osascript fallback
  Shell.swift              process helpers: shell quoting, capture, off-pool blocking runs
  Keychain.swift           per-provider PAT and Linear key storage
  AppSettings.swift        @Observable settings persisted to UserDefaults
  LaunchAgent.swift        install/remove launchd LaunchAgent
Sources/HookKit/           shared with the helper: hook record, paths, the handler itself
Sources/PRWatchHook/       `pr-watch-hook` executable (Foundation only, bundled in Contents/Helpers)
Tests/PRWatchTests/        Swift Testing suites (rules, mergeable dedupe, PR parsing, agent sessions, plans, hooks, work items, Linear)
build.sh / test.sh
scripts/toolchain.sh       CLT workarounds sourced by both (SDK pin, swift-testing plugin path)
```
