import SwiftUI

/// One project plan: a readiness list, the lane × dependency-depth map of the PR map board, and
/// all its rows.
struct PlansView: View {
    let plan: ProjectPlan
    var extra: [PullRequest] = []   // PRs carrying a ticket of the plan without being one of its rows
    @Environment(PlanStore.self) private var plans
    @AppStorage("planMode") private var mode = Mode.next
    @State private var filter: Filter?
    @State private var selected: String?

    enum Mode: String, CaseIterable, Identifiable {
        case next = "Next up", map = "Map", rows = "All rows"
        var id: String { rawValue }
    }

    enum Filter: Hashable { case status(PlanStatus), readiness(String) }

    var body: some View {
        let items = plans.items(plan)
        VStack(spacing: 0) {
            PlanErrors(only: (plan.id as NSString).lastPathComponent)
            chips(items).padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            switch mode {
            case .next: PlanListView(plan: plan, items: items, filter: filter, extra: extra)
            case .map: PlanMapView(plan: plan, items: items, filter: filter, selected: $selected)
            case .rows: PlanRowsView(plan: plan, items: items, filter: filter)
            }
        }
        .navigationTitle(plan.title)
        .navigationSubtitle(plan.file.summary ?? "")
        .toolbar {
            ToolbarItemGroup {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if let url = plan.file.boardUrl.flatMap(URL.init(string:)) {
                    Button { NSWorkspace.shared.open(url) } label: { Label("Board", systemImage: "safari") }
                        .help("Open the PR map board")
                }
                Button { NSWorkspace.shared.selectFile(plan.id, inFileViewerRootedAtPath: "") } label: {
                    Label("Reveal plan file", systemImage: "doc.text")
                }
                .help("Reveal the plan file in Finder")
            }
        }
        .onChange(of: plan.id) { selected = nil; filter = nil }
    }

    private func chips(_ items: [PlanItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach([PlanStatus.todo, .draft, .waitingForReview, .review, .done], id: \.self) { s in
                    chip(s.label, count: items.filter { $0.status == s }.count, color: s.color, value: .status(s))
                }
                Divider().frame(height: 14)
                chip("Deps met", count: items.filter { [.merge, .met].contains($0.readiness) }.count,
                     color: .green, value: .readiness("met"), dashed: true)
                chip("Can start", count: items.filter { $0.readiness == .start }.count,
                     color: .green, value: .readiness("start"), dashed: true)
                chip("Blocked", count: items.filter { $0.readiness?.key == "blocked" }.count,
                     color: .secondary, value: .readiness("blocked"), dashed: true)
            }
        }
    }

    private func chip(_ text: String, count: Int, color: Color, value: Filter, dashed: Bool = false) -> some View {
        let on = filter == value
        return Button { filter = on ? nil : value } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
                Text("\(count)").fontWeight(.semibold).monospacedDigit()
            }
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(on ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Color.accentColor : .secondary.opacity(0.3),
                                            style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 2] : [])))
        }
        .buttonStyle(.plain)
        .help(on ? "Show all" : "Highlight only these")
    }
}

/// Plan files that failed to load: `only` that file's error, plus those of files with no loaded
/// copy to show instead; all of them when `only` is nil.
struct PlanErrors: View {
    var only: String? = nil
    @Environment(PlanStore.self) private var plans

    var body: some View {
        let loaded = Set(plans.plans.map { ($0.id as NSString).lastPathComponent })
        let shown = plans.errors.filter { only == nil || $0.key == only || !loaded.contains($0.key) }
        ForEach(shown.sorted(by: { $0.key < $1.key }), id: \.key) { name, error in
            Label("\(name): \(error)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 4)
        }
    }
}

struct NoPlansView: View {
    @Environment(PlanStore.self) private var plans

    var body: some View {
        VStack(spacing: 0) {
            PlanErrors()
            ContentUnavailableView {
                Label("No project plans", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("Plans are `*.plan.json` files in \(plans.settings.planFolder). The pr-map skill writes one per project.")
            } actions: {
                Button("Open folder") {
                    try? FileManager.default.createDirectory(atPath: plans.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: plans.folder))
                }
            }
        }
        .navigationTitle("Projects")
    }
}

extension PlansView.Filter {
    func matches(_ item: PlanItem) -> Bool {
        switch self {
        case .status(let s): item.status == s
        case .readiness("met"): item.readiness == .met || item.readiness == .merge
        case .readiness(let k): item.readiness?.key == k
        }
    }
}

extension PlanStatus {
    var color: Color {
        switch self {
        case .todo: .gray
        case .draft: .purple
        case .waitingForReview: .orange
        case .review: .blue
        case .done: .green
        }
    }
}

// MARK: - List

struct PlanListView: View {
    let plan: ProjectPlan
    let items: [PlanItem]
    let filter: PlansView.Filter?
    var extra: [PullRequest] = []
    @State private var expanded: Set<String> = []
    @State private var showMerged = false

    var body: some View {
        let shown = items.filter { filter?.matches($0) ?? true }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                section("Ready to merge", "checkmark.seal.fill", .green, shown.filter { $0.readiness == .merge })
                section("Can go to master", "arrow.up.forward.circle", .green, shown.filter { $0.readiness == .met })
                section("Can start", "play.circle", .green, shown.filter { $0.readiness == .start })
                section("Blocked", "lock.fill", .secondary, shown.filter { $0.readiness?.key == "blocked" })
                if !extra.isEmpty {
                    sectionTitle("Not in the plan", "questionmark.circle", .orange, extra.count)
                        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
                        .help("PRs carrying a ticket of this plan that no row points at")
                    ForEach(extra) { pr in
                        PRRow(pr: pr).padding(.horizontal, 12)
                        Divider().padding(.leading, 12)
                    }
                }
                let merged = shown.filter { $0.readiness == nil }
                if !merged.isEmpty {
                    DisclosureGroup(isExpanded: $showMerged) {
                        rows(merged)
                    } label: {
                        sectionTitle("Merged", "arrow.triangle.merge", .purple, merged.count)
                    }
                    .padding(.horizontal, 12).padding(.top, 10)
                }
                notes
            }
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder private func section(_ title: String, _ symbol: String, _ color: Color, _ list: [PlanItem]) -> some View {
        if !list.isEmpty {
            sectionTitle(title, symbol, color, list.count).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
            rows(list)
        }
    }

    private func sectionTitle(_ title: String, _ symbol: String, _ color: Color, _ count: Int) -> some View {
        Label("\(title) · \(count)", systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(color)
    }

    private func rows(_ list: [PlanItem]) -> some View {
        ForEach(list.sorted(by: rank)) { item in
            PlanItemRow(plan: plan, item: item, items: items, expanded: expanded.contains(item.id)) {
                withAnimation(.snappy(duration: 0.2)) {
                    if expanded.contains(item.id) { expanded.remove(item.id) } else { expanded.insert(item.id) }
                }
            }
            .padding(.horizontal, 12)
            Divider().padding(.leading, 12)
        }
    }

    /// Next-in-lane first, then by lane and plan order.
    private func rank(_ a: PlanItem, _ b: PlanItem) -> Bool {
        if (a.row.next ?? false) != (b.row.next ?? false) { return a.row.next ?? false }
        let lanes = (plan.file.lanes ?? []).map(\.id)
        let la = lanes.firstIndex(of: a.row.lane ?? "") ?? lanes.count, lb = lanes.firstIndex(of: b.row.lane ?? "") ?? lanes.count
        return la != lb ? la < lb : (a.row.order ?? 0) < (b.row.order ?? 0)
    }

    @ViewBuilder private var notes: some View {
        let groups = [("Blocked decisions", plan.file.blocked ?? []), ("Decisions taken", plan.file.defaults ?? [])]
        ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { title, list in
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(list, id: \.self) { Text("• " + $0).font(.caption).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                sectionTitle(title, "list.bullet", .secondary, list.count)
            }
            .padding(.horizontal, 12).padding(.top, 10)
        }
    }
}

/// Every row of the plan in file order.
struct PlanRowsView: View {
    let plan: ProjectPlan
    let items: [PlanItem]
    let filter: PlansView.Filter?
    @State private var expanded: Set<String> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items.filter { filter?.matches($0) ?? true }) { item in
                    PlanItemRow(plan: plan, item: item, items: items, expanded: expanded.contains(item.id)) {
                        withAnimation(.snappy(duration: 0.2)) {
                            if expanded.contains(item.id) { expanded.remove(item.id) } else { expanded.insert(item.id) }
                        }
                    }
                    .padding(.horizontal, 12)
                    Divider().padding(.leading, 12)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct PlanItemRow: View {
    let plan: ProjectPlan
    let item: PlanItem
    let items: [PlanItem]
    let expanded: Bool
    let toggle: () -> Void
    var reason: ReasonLine? = nil
    @Environment(AgentStore.self) private var agents

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(item.status.color).frame(width: 4, height: 30)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.row.displayLabel).fontWeight(.semibold)
                        PlanRef(plan: plan, row: item.row)
                        Text(item.row.title ?? "").lineLimit(1)
                    }
                    PlanBadges(plan: plan, item: item, items: items)
                    if let reason { reason.font(.caption) }
                    if let note = item.row.note, item.status != .done {
                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(expanded ? nil : 1)
                    }
                }
                Spacer(minLength: 6)
                if let pr = item.pr, let session = agents.session(for: pr), session.state != .inactive {
                    AgentStateBadge(session: session).help("Agent: \(session.displayTitle) — \(session.stateHelp)")
                }
                PlanLinks(plan: plan, item: item)
            }
            if expanded {
                PlanItemDetail(plan: plan, item: item, items: items).padding(.leading, 12)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
    }
}

/// `#123` (a box marks another repo's PR), or the ticket of a row without a PR.
struct PlanRef: View {
    let plan: ProjectPlan
    let row: PlanRow

    var body: some View {
        if let n = row.pr {
            let repo = plan.repo(of: row) ?? ""
            HStack(spacing: 2) {
                if repo.lowercased() != plan.file.repo?.lowercased() { Image(systemName: "shippingbox").imageScale(.small) }
                Text(verbatim: "#\(n)")
            }
            .font(.caption.monospaced()).foregroundStyle(.secondary)
            .help(repo)
        } else if let t = row.ticket {
            Text(verbatim: t).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }
}

struct PlanBadges: View {
    let plan: ProjectPlan
    let item: PlanItem
    let items: [PlanItem]
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            if !compact { capsule(item.status.label, item.status.color) }
            // On a card the border already says the deps are met.
            if let r = item.readiness, !(compact && r == .met) { readinessBadge(r) }
            if item.closed { capsule("closed", .red) }
            if let pr = item.pr, item.status != .done {
                switch pr.ciState {
                case .failure?, .error?: capsule("CI red", .red)
                case .pending?, .expected?: capsule("CI running", .orange)
                default: EmptyView()
                }
                if pr.reviewDecision == .approved {
                    capsule("approved", .green)
                } else if !pr.isDraft {
                    let need = plan.file.requiredApprovals
                    capsule(need.map { "\(pr.approvers.count)/\($0) approvals" } ?? "\(pr.approvers.count) approvals", .blue)
                }
                if pr.mergeable == .conflicting { capsule("conflict", .orange) }
                if pr.awaitingMyReply > 0 { capsule("\(pr.awaitingMyReply) to reply", .orange) }
            }
            if item.row.next == true, item.status != .done { capsule("next", .accentColor) }
            if !compact, let lane = item.row.lane { capsule(laneName(lane), .secondary) }
        }
        .lineLimit(1)
    }

    private func laneName(_ id: String) -> String {
        plan.file.lanes?.first { $0.id == id }?.name ?? id
    }

    @ViewBuilder private func readinessBadge(_ r: Readiness) -> some View {
        switch r {
        case .merge: capsule("Ready to merge", .green, filled: true)
        case .met: capsule("Deps met", .green)
        case .start: capsule("Can start", .green)
        case .blocked(let waits):
            let names = waits.compactMap { id in items.first { $0.id == id }?.row.displayLabel }
            capsule("Waits on " + names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " +\(names.count - 2)" : ""), .secondary)
        }
    }

    private func capsule(_ text: String, _ color: Color, filled: Bool = false) -> some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(filled ? color : color.opacity(0.15), in: Capsule())
            .foregroundStyle(filled ? .white : color)
    }
}

struct PlanLinks: View {
    let plan: ProjectPlan
    let item: PlanItem

    var body: some View {
        HStack(spacing: 6) {
            if let url = githubURL {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.triangle.pull") }
                    .buttonStyle(.borderless).help("Open the PR on GitHub").linkCursor()
            }
            if let url = plan.linearURL(item.row) {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "ticket") }
                    .buttonStyle(.borderless).help("Open \(item.row.ticket ?? "") in Linear").linkCursor()
            }
        }
    }

    private var githubURL: URL? {
        if let pr = item.pr { return URL(string: pr.url) }
        guard let n = item.row.pr, let repo = plan.repo(of: item.row) else { return nil }
        return URL(string: "https://github.com/\(repo)/pull/\(n)")
    }
}

/// Scope, what it needs and unblocks, and who the PR waits on.
struct PlanItemDetail: View {
    let plan: ProjectPlan
    let item: PlanItem
    let items: [PlanItem]

    var body: some View {
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let name = { (id: String) in byId[id].map { "\($0.row.displayLabel) (\($0.status.label.lowercased()))" } ?? id }
        let unblocks = items.filter { ($0.row.deps ?? []).contains(item.id) }.map(\.row.displayLabel)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            if let deps = item.row.deps, !deps.isEmpty { line("Needs", deps.map(name).joined(separator: ", ")) }
            if let soft = item.row.soft, !soft.isEmpty { line("Works end to end after", soft.map(name).joined(separator: ", ")) }
            if !unblocks.isEmpty { line("Unblocks", unblocks.joined(separator: ", ")) }
            if let pr = item.pr {
                if !pr.approvers.isEmpty { line("Approved", pr.approvers.joined(separator: ", "), .green) }
                if !pr.changeRequesters.isEmpty { line("Changes requested", pr.changeRequesters.joined(separator: ", "), .red) }
                if !pr.pendingReviewers.isEmpty { line("Waiting on", pr.pendingReviewers.joined(separator: ", "), .orange) }
            }
            if let size = item.row.size { line("Size", size) }
            if let scope = item.row.scope { line("Scope", scope) }
            if let note = item.row.note { line("Now", note) }
        }
        .font(.caption)
        .textSelection(.enabled)
    }

    private func line(_ key: String, _ value: String, _ color: Color = .primary) -> some View {
        GridRow {
            Text(key).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Map

struct PlanMapView: View {
    let plan: ProjectPlan
    let items: [PlanItem]
    let filter: PlansView.Filter?
    @Binding var selected: String?
    @AppStorage("planZoom") private var zoom = 1.0
    @State private var pinchBase: Double?
    @State private var hovered: String?

    private static let zooms = [0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1, 1.15, 1.3, 1.5]

    var body: some View {
        let layout = layoutPlan(plan)
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let focus = hovered.map { relatedRows($0, in: plan.file.prs) }
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    PlanCanvas(plan: plan, items: items, layout: layout, focus: focus, filter: filter, selected: selected,
                               hover: { id, on in hovered = on ? id : (hovered == id ? nil : hovered) },
                               tap: { id in selected = selected == id ? nil : id })
                        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                        .scaleEffect(zoom, anchor: .topLeading)
                        .frame(width: layout.size.width * zoom, height: layout.size.height * zoom, alignment: .topLeading)
                }
                .gesture(MagnifyGesture()
                    .onChanged { v in
                        let base = pinchBase ?? zoom
                        pinchBase = base
                        zoom = min(1.5, max(0.2, base * v.magnification))
                    }
                    .onEnded { _ in pinchBase = nil })
                .overlay(alignment: .topTrailing) { zoomBar(fit: geo.size.width / max(layout.size.width, 1)) }
            }
            if let id = selected, let item = byId[id] {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(item.row.displayLabel).fontWeight(.semibold)
                            PlanRef(plan: plan, row: item.row)
                            Text(item.row.title ?? "")
                            Spacer()
                            PlanLinks(plan: plan, item: item)
                            Button { selected = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
                        }
                        PlanBadges(plan: plan, item: item, items: items)
                        PlanItemDetail(plan: plan, item: item, items: items)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
            }
        }
    }

    private func zoomBar(fit: Double) -> some View {
        HStack(spacing: 4) {
            Button { step(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                .keyboardShortcut("-", modifiers: .command).help("Zoom out (⌘−)")
            Text("\(Int((zoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 40)
            Button { step(1) } label: { Image(systemName: "plus.magnifyingglass") }
                .keyboardShortcut("=", modifiers: .command).help("Zoom in (⌘+)")
            Button("Fit") { zoom = min(1.5, max(0.2, fit - 0.005)) }.help("Fit the width of the window")
            Button("100%") { zoom = 1 }.keyboardShortcut("0", modifiers: .command).help("Actual size (⌘0)")
                .disabled(abs(zoom - 1) < 0.001)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .padding(8)
    }

    private func step(_ dir: Int) {
        let next = dir > 0 ? Self.zooms.first { $0 > zoom + 0.001 } : Self.zooms.last { $0 < zoom - 0.001 }
        if let next { withAnimation(.snappy(duration: 0.15)) { zoom = next } }
    }
}

/// One row on the map; the border shows readiness like the board's cards.
struct PlanCard: View {
    let plan: ProjectPlan
    let item: PlanItem
    let items: [PlanItem]
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(item.row.displayLabel).font(.system(size: 13, weight: .semibold))
                PlanRef(plan: plan, row: item.row)
                Spacer(minLength: 2)
                Text(item.status.label.uppercased()).font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(item.status.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(item.status.color)
            }
            Text(item.row.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            PlanBadges(plan: plan, item: item, items: items, compact: true)
            if let note = item.row.note, item.status != .done {
                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 7)
        .frame(width: PlanLayout.cardWidth, height: PlanLayout.cardHeight, alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8)
                .fill(item.status.color).frame(width: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(borderColor, style: border))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2.5) }
        }
        .opacity(item.readiness?.key == "blocked" ? 0.65 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .help([item.row.displayLabel, item.row.title, item.row.note].compactMap { $0 }.joined(separator: " · "))
    }

    private var background: Color {
        item.readiness == .merge ? Color.green.opacity(0.14) : Color(nsColor: .controlBackgroundColor)
    }

    private var borderColor: Color {
        switch item.readiness {
        case .merge?, .met?, .start?: .green
        default: .secondary.opacity(0.35)
        }
    }

    private var border: StrokeStyle {
        switch item.readiness {
        case .merge?: StrokeStyle(lineWidth: 2)
        case .met?: StrokeStyle(lineWidth: 1.5)
        case .start?, .blocked?: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
        case nil: StrokeStyle(lineWidth: 1)
        }
    }
}

/// Lane bands, dependency arrows and cards at their laid-out positions, at 100%.
struct PlanCanvas: View {
    let plan: ProjectPlan
    let items: [PlanItem]
    let layout: PlanLayout
    let focus: Set<String>?           // hovered row and its relatives; the rest fade
    let filter: PlansView.Filter?
    let selected: String?
    let hover: (String, Bool) -> Void
    let tap: (String) -> Void

    var body: some View {
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.lanes.enumerated()), id: \.element.id) { i, lane in
                Rectangle()
                    .fill(i.isMultiple(of: 2) ? Color.secondary.opacity(0.07) : .clear)
                    .frame(width: layout.size.width, height: lane.height)
                    .overlay(alignment: .bottom) { Divider() }
                    .overlay(alignment: .topLeading) {
                        Text(lane.name.uppercased())
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: PlanLayout.left - 20, alignment: .leading)
                            .padding(.leading, 12).padding(.top, PlanLayout.lanePad + 4)
                    }
                    .offset(y: lane.y)
            }
            edges
            ForEach(plan.file.prs) { row in
                if let item = byId[row.id], let at = layout.positions[row.id] {
                    PlanCard(plan: plan, item: item, items: items, selected: selected == row.id)
                        .opacity(dimmed(item) ? 0.22 : 1)
                        .onHover { hover(row.id, $0) }
                        .onTapGesture { tap(row.id) }
                        .offset(x: at.x, y: at.y)
                }
            }
        }
    }

    private func dimmed(_ item: PlanItem) -> Bool {
        if let focus { return !focus.contains(item.id) }
        return filter.map { !$0.matches(item) } ?? false
    }

    private var edges: some View {
        Canvas { ctx, _ in
            for row in plan.file.prs {
                let links = (row.deps ?? []).map { ($0, false) } + (row.soft ?? []).map { ($0, true) }
                for (dep, soft) in links {
                    guard let a = layout.positions[dep], let b = layout.positions[row.id] else { continue }
                    let p1 = CGPoint(x: a.x + PlanLayout.cardWidth, y: a.y + PlanLayout.cardHeight / 2)
                    let p2 = CGPoint(x: b.x, y: b.y + PlanLayout.cardHeight / 2)
                    let mx = (p1.x + p2.x) / 2
                    var path = Path()
                    path.move(to: p1)
                    path.addCurve(to: p2, control1: CGPoint(x: mx, y: p1.y), control2: CGPoint(x: mx, y: p2.y))
                    let hot = focus.map { $0.contains(dep) && $0.contains(row.id) } ?? false
                    let color: Color = hot ? .accentColor : .secondary.opacity(focus == nil ? 0.55 : 0.15)
                    ctx.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: hot ? 2.2 : 1.3, dash: soft ? [5, 4] : []))
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .allowsHitTesting(false)
    }
}
