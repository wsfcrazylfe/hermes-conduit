//
//  PandoraTimelineDock.swift
//  Pandora
//
//  Pandora's session timeline (the pandora-ui plugin's session-timeline
//  route): the chat's weighted task tree and its interval reports (15m/1h/4h,
//  the host writes them by itself), shown above the composer in the desktop
//  panel's arrangement: a bar with the total progress, then a sheet with a
//  task-tree tab and a reports tab (filtered by layer), refreshed every 5
//  seconds while the chat shows. A task's circle toggles done / todo through
//  `/api/plugins/pandora-ui/session-timeline/mutate`.
//

import SwiftUI

struct PandoraTimelineTask: Identifiable, Equatable {
    let id: String
    let title: String
    let note: String
    let status: String
    let weight: Double
    let progress: Double
    let parentId: String?
}

struct PandoraTimelineReport: Identifiable, Equatable {
    let id: String
    let layer: String
    let time: String
    let title: String
    let summary: String
    /// The host wrote this report by itself on its 15m / 1h / 4h timer.
    let auto: Bool

    init(id: String, layer: String, time: String, title: String, summary: String, auto: Bool = false) {
        self.id = id
        self.layer = layer
        self.time = time
        self.title = title
        self.summary = summary
        self.auto = auto
    }
}

/// The task list flattened into rows with a depth: parents before their
/// children, orphans and cycle members at depth 0 (never lost), the way the
/// desktop timeline panel walks the tree.
enum PandoraTimelineTree {
    static func rows(_ tasks: [PandoraTimelineTask]) -> [(task: PandoraTimelineTask, depth: Int)] {
        let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [String: [PandoraTimelineTask]] = [:]
        var roots: [PandoraTimelineTask] = []
        for task in tasks {
            let parent = task.parentId ?? ""
            if !parent.isEmpty, parent != task.id, byId[parent] != nil {
                children[parent, default: []].append(task)
            } else {
                roots.append(task)
            }
        }
        var out: [(task: PandoraTimelineTask, depth: Int)] = []
        var seen: Set<String> = []
        func walk(_ task: PandoraTimelineTask, _ depth: Int) {
            if !task.id.isEmpty {
                if seen.contains(task.id) { return }
                seen.insert(task.id)
            }
            out.append((task, depth))
            for child in children[task.id] ?? [] { walk(child, depth + 1) }
        }
        for root in roots { walk(root, 0) }
        // Tasks caught in a cycle (no root reaches them) still appear, unindented.
        for task in tasks where !task.id.isEmpty && !seen.contains(task.id) {
            out.append((task, 0))
        }
        return out
    }
}

struct PandoraTimelineDock: View {
    let appState: AppState
    let openChatID: String?
    /// The chat shows (the app is active, the tab and the chat on screen):
    /// the poll stops while it doesn't.
    let isShowing: Bool
    /// The chat's turn runs: a refresh reads once more when the turn ends, as
    /// the host writes the turn's progress and reports then.
    let isBusy: Bool

    /// How often the timeline is read while the chat shows (the desktop panel
    /// polls the same route every 5 s).
    private static let refreshInterval: Duration = .seconds(5)

    @State private var tasks: [PandoraTimelineTask] = []
    @State private var reports: [PandoraTimelineReport] = []
    @State private var totalPct: Double = 0
    /// The session the tasks and reports on hand belong to; nil until a read
    /// for `openChatID` comes back. The bar waits for it, so the last chat's
    /// numbers never show over this one.
    @State private var loadedSession: String?
    /// The first read for the chat on screen failed.
    @State private var loadFailed = false
    @State private var showsSheet = false
    @State private var busyTask: String?
    /// Which panel of the sheet: the task tree, or the reports.
    @State private var showsReports = false
    /// The reports' layer filter: "all", "15m", "1h" or "4h".
    @State private var layer = "all"
    /// Counts the turn-end refreshes issued as the poll key changes.
    @State private var turnEndRefreshes = 0

    private var tasksShown: [PandoraTimelineTask] {
        loadedSession == openChatID ? tasks : []
    }

    private var reportsShown: [PandoraTimelineReport] {
        loadedSession == openChatID ? reports : []
    }

    private var totalShown: Double {
        loadedSession == openChatID ? totalPct : 0
    }

    private var doneCount: Int { tasksShown.filter { $0.status == "done" }.count }

    var body: some View {
        Group {
            if chatIDShown {
                Button { showsSheet = true } label: { bar }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, chatIDShown ? 6 : 0)
        .task(id: pollKey) {
            await poll()
        }
        .onChange(of: isBusy) { _, busy in
            guard !busy else { return }
            turnEndRefreshes &+= 1
        }
        .sheet(isPresented: $showsSheet) { sheet }
    }

    private var chatIDShown: Bool {
        // A chat on screen shows the bar even before its first read comes
        // back: an empty bar beats no bar, and the sheet says why it is empty.
        guard let sid = openChatID, !sid.isEmpty else { return false }
        return true
    }

    /// A new chat, a new visibility or a turn's end starts the poll over:
    /// the task the last one ran in is cancelled with the old id.
    private var pollKey: String {
        "\(openChatID ?? "")|\(isShowing)|\(turnEndRefreshes)"
    }

    // MARK: - Poll

    /// Reads the chat's timeline now and every 5 s while it shows; leaving
    /// (chat change, the chat ceasing to show) cancels the task and stops it.
    private func poll() async {
        guard let sid = openChatID, !sid.isEmpty else {
            tasks = []
            reports = []
            totalPct = 0
            loadedSession = nil
            loadFailed = false
            return
        }
        if loadedSession != sid {
            tasks = []
            reports = []
            totalPct = 0
            loadedSession = nil
            loadFailed = false
        }
        guard isShowing else { return }
        // Diagnostic heartbeat: the host logs every poll, so a bar that never
        // appears can be told apart from a poll that never runs.
        if let bridge = appState.dashboardTicketBridge {
            _ = try? await bridge.requestJSON(
                path: "/api/plugins/pandora-ui/timeline-ping?sid=\(sid)&showing=1"
            )
        }
        repeat {
            await reload(sid)
            guard !Task.isCancelled, openChatID == sid, isShowing else { return }
            try? await Task.sleep(for: Self.refreshInterval)
        } while !Task.isCancelled
    }

    // MARK: - Bar

    private var bar: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet.indent")
                .scaledFont(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(verbatim: AppLocalization.string("Timeline", table: .chat))
                .scaledFont(.caption.weight(.semibold))
            ProgressTrack(pct: totalShown, height: 6)
            Text(verbatim: "\(Int(totalShown.rounded()))%")
                .scaledFont(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if !tasksShown.isEmpty {
                Text(verbatim: "\(doneCount)/\(tasksShown.count)")
                    .scaledFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.up")
                .scaledFont(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1) }
    }

    // MARK: - Sheet

    private var sheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !tasksShown.isEmpty {
                    totalHeader
                }
                if !tasksShown.isEmpty || !reportsShown.isEmpty {
                    panelTabs
                }
                if showsReports {
                    reportsPane
                } else if tasksShown.isEmpty {
                    ScrollView { emptyPane }
                } else {
                    ScrollView {
                        taskTree
                            .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(Text(verbatim: AppLocalization.string("Timeline", table: .chat)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { showsSheet = false } label: { Text(verbatim: AppLocalization.string("Done")) }
                }
            }
        }
    }

    private var totalHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "\(Int(totalShown.rounded()))%")
                .scaledFont(.title2.weight(.semibold))
                .monospacedDigit()
            ProgressTrack(pct: totalShown, height: 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var panelTabs: some View {
        HStack(spacing: 6) {
            panelTab(AppLocalization.string("Tasks"), count: tasksShown.count, active: !showsReports) { showsReports = false }
            panelTab(AppLocalization.string("Reports"), count: reportsShown.count, active: showsReports) { showsReports = true }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func panelTab(_ label: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: "\(label) \(count)")
                .scaledFont(.footnote.weight(active ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Task tree

    private var taskTree: some View {
        let rows = PandoraTimelineTree.rows(tasksShown)
        return VStack(alignment: .leading, spacing: 4) {
            // A tuple has no key path, so the rows are walked by index.
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                taskRow(row.task, depth: row.depth)
            }
        }
        .padding(.horizontal, 8)
    }

    private func taskRow(_ task: PandoraTimelineTask, depth: Int) -> some View {
        let pct = min(max(task.progress, 0), 1) * 100
        let done = task.status == "done"
        return HStack(alignment: .top, spacing: 8) {
            Button {
                Task { await toggle(task) }
            } label: {
                Image(systemName: icon(for: task.status))
                    .scaledFont(.body)
                    .foregroundStyle(color(for: task.status))
            }
            .buttonStyle(.plain)
            .disabled(busyTask != nil)
            .accessibilityLabel(Text(verbatim: task.title.isEmpty ? task.id : task.title))
            .accessibilityHint(Text(verbatim: done
                ? AppLocalization.string("Mark as Not Done", table: .chat)
                : AppLocalization.string("Mark as Done", table: .chat)))
            .padding(.leading, CGFloat(depth) * 16)
            .overlay(alignment: .leading) {
                if depth > 0 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 1)
                        .padding(.leading, CGFloat(depth) * 16 - 4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: task.title.isEmpty ? task.id : task.title)
                        .scaledFont(.subheadline.weight(.semibold))
                        .strikethrough(done)
                        .foregroundStyle(done ? .secondary : .primary)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                    Text(verbatim: "×\(formatWeight(task.weight))")
                        .scaledFont(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Text(verbatim: statusLabel(task.status))
                        .scaledFont(.caption2)
                        .foregroundStyle(color(for: task.status))
                }
                HStack(spacing: 6) {
                    ProgressTrack(pct: pct, height: 5)
                    Text(verbatim: "\(Int(pct.rounded()))%")
                        .scaledFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                if !task.note.isEmpty {
                    Text(verbatim: task.note)
                        .scaledFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .opacity(done ? 0.75 : 1)
    }

    // MARK: - Reports

    private var reportsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                layerFilter
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                let shown = shownReports
                if shown.isEmpty {
                    Text(verbatim: reportsShown.isEmpty
                        ? "\(AppLocalization.string("Reports")) · —"
                        : "\(layer) · —")
                        .scaledFont(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                } else {
                    ForEach(shown) { report in
                        reportRow(report)
                        if report.id != shown.last?.id {
                            Divider().padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
    }

    /// The layer filter: every report, or just the 15m / 1h / 4h ones.
    private var layerFilter: some View {
        HStack(spacing: 6) {
            layerChip(label: AppLocalization.string("All"), value: "all")
            ForEach(["15m", "1h", "4h"], id: \.self) { item in
                layerChip(label: item, value: item)
            }
            Spacer(minLength: 0)
        }
    }

    private func layerChip(label: String, value: String) -> some View {
        let active = layer == value
        return Button { layer = value } label: {
            Text(verbatim: label)
                .scaledFont(.caption.weight(active ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    private var shownReports: [PandoraTimelineReport] {
        guard layer != "all" else { return reportsShown }
        return reportsShown.filter { $0.layer == layer }
    }

    private func reportRow(_ report: PandoraTimelineReport) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: report.layer.isEmpty ? "15m" : report.layer)
                    .scaledFont(.caption2.monospaced().weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                if report.auto {
                    Text(verbatim: AppLocalization.string("Auto"))
                        .scaledFont(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: report.title)
                    .scaledFont(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if !report.time.isEmpty {
                    Text(verbatim: report.time)
                        .scaledFont(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if !report.summary.isEmpty {
                Text(verbatim: report.summary)
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Empty state

    @ViewBuilder
    private var emptyPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: AppLocalization.string("Timeline", table: .chat))
                .scaledFont(.subheadline.weight(.semibold))
            Text(verbatim: loadFailed
                ? AppLocalization.string("Couldn’t load the timeline.", table: .chat)
                : AppLocalization.string("No timeline for this chat yet.", table: .chat))
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if let sid = openChatID { Task { await reload(sid) } }
            } label: {
                Text(verbatim: AppLocalization.string("Reload", table: .chat))
                    .scaledFont(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 24)
    }

    // MARK: - Status helpers

    private func icon(for status: String) -> String {
        switch status {
        case "done": return "checkmark.circle.fill"
        case "running": return "circle.lefthalf.filled"
        case "blocked": return "exclamationmark.circle.fill"
        default: return "circle"
        }
    }

    private func color(for status: String) -> Color {
        switch status {
        case "done": return .green
        case "running": return .accentColor
        case "blocked": return .orange
        default: return .secondary
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status {
        case "done": return AppLocalization.string("Done")
        case "running": return AppLocalization.string("Running")
        case "blocked": return AppLocalization.string("Blocked")
        default: return AppLocalization.string("To do", table: .chat)
        }
    }

    private func formatWeight(_ weight: Double) -> String {
        weight == weight.rounded() ? String(Int(weight)) : String(format: "%.1f", weight)
    }

    // MARK: - Mutate

    private func toggle(_ task: PandoraTimelineTask) async {
        guard let sid = openChatID, let bridge = appState.dashboardTicketBridge, busyTask == nil else { return }
        busyTask = task.id
        defer { busyTask = nil }
        let next = task.status == "done" ? "todo" : "done"
        do {
            _ = try await bridge.requestJSON(
                path: "/api/plugins/pandora-ui/session-timeline/mutate",
                method: "POST",
                body: ["session_id": sid, "action": "set_task_status", "id": task.id, "status": next]
            )
            await reload(sid)
        } catch {
            // Leave the row as it was; the next reload will show the host's answer.
        }
    }

    // MARK: - Load

    private func reload(_ sid: String) async {
        guard let bridge = appState.dashboardTicketBridge else { return }
        let encoded = sid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sid
        do {
            let json = try await bridge.requestJSON(path: "/api/plugins/pandora-ui/session-timeline?session_id=\(encoded)")
            guard openChatID == sid else { return }
            let rawTasks = json["tasks"] as? [[String: Any]] ?? []
            tasks = rawTasks.compactMap { t in
                guard let id = t["id"] as? String, !id.isEmpty else { return nil }
                return PandoraTimelineTask(
                    id: id,
                    title: t["title"] as? String ?? "",
                    note: t["note"] as? String ?? "",
                    status: t["status"] as? String ?? "todo",
                    weight: (t["weight"] as? NSNumber)?.doubleValue ?? 1,
                    progress: (t["progress"] as? NSNumber)?.doubleValue ?? 0,
                    parentId: t["parent_id"] as? String
                )
            }
            let rawReports = json["reports"] as? [[String: Any]] ?? []
            reports = rawReports.compactMap { r in
                guard let id = r["id"] as? String, !id.isEmpty else { return nil }
                return PandoraTimelineReport(
                    id: id,
                    layer: r["layer"] as? String ?? "",
                    time: r["time"] as? String ?? r["created_at"] as? String ?? "",
                    title: r["title"] as? String ?? "",
                    summary: r["summary"] as? String ?? "",
                    auto: Self.boolValue(r["auto"])
                )
            }
            totalPct = (json["total_progress_pct"] as? NSNumber)?.doubleValue ?? 0
            loadedSession = sid
            loadFailed = false
        } catch {
            guard openChatID == sid else { return }
            // Keep what the last read gave; a first read that failed says so
            // in the sheet instead of showing a chat with no timeline.
            if loadedSession != sid {
                loadFailed = true
            }
        }
    }

    /// A flag the host sends as a JSON bool (or 0/1): "auto" marks a report
    /// the host wrote by itself on its 15m / 1h / 4h timer.
    private static func boolValue(_ raw: Any?) -> Bool {
        if let flag = raw as? Bool { return flag }
        if let number = raw as? NSNumber { return number.doubleValue != 0 }
        return false
    }

    // MARK: - Pieces

    /// The filled part of a progress bar, 0…100 into `pct`'s scale in
    /// task.progress (0…1) — callers hand the percentage already in 0…100.
    private struct ProgressTrack: View {
        let pct: Double
        let height: CGFloat

        var body: some View {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(3, geometry.size.width * CGFloat(min(max(pct / 100, 0), 1))))
                }
            }
            .frame(height: height)
        }
    }
}
