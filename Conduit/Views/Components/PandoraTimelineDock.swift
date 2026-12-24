//
//  PandoraTimelineDock.swift
//  Conduit
//
//  Pandora's session timeline (the pandora-timeline plugin): the chat's
//  weighted task tree and interval reports, read over
//  `plugin.pandora-timeline.tree` / `.reports` and shown above the composer.
//  Tapping the bar opens the whole tree and its reports; a task's circle
//  toggles done / todo through `plugin.pandora-timeline.mutate`.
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
}

struct PandoraTimelineDock: View {
    let appState: AppState
    let openChatID: String?

    @State private var tasks: [PandoraTimelineTask] = []
    @State private var reports: [PandoraTimelineReport] = []
    @State private var totalPct: Double = 0
    @State private var loadedSession: String?
    @State private var showsSheet = false
    @State private var busyTask: String?

    private var shows: Bool {
        guard let sid = openChatID, loadedSession == sid else { return false }
        return !tasks.isEmpty || !reports.isEmpty
    }

    private var doneCount: Int { tasks.filter { $0.status == "done" }.count }

    var body: some View {
        Group {
            if shows {
                Button { showsSheet = true } label: { bar }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, shows ? 6 : 0)
        .task(id: openChatID) { await reload() }
        .onChange(of: appState.isBusy) { _, busy in
            if !busy { Task { await reload() } }
        }
        .sheet(isPresented: $showsSheet) { sheet }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet.indent")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(verbatim: AppLocalization.string("Timeline", table: .chat))
                .font(.caption.weight(.semibold))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(3, geometry.size.width * CGFloat(min(max(totalPct / 100, 0), 1))))
                }
            }
            .frame(height: 6)
            Text(verbatim: "\(Int(totalPct.rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if !tasks.isEmpty {
                Text(verbatim: "\(doneCount)/\(tasks.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.up")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1) }
    }

    private var sheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !tasks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "\(Int(totalPct.rounded()))%")
                                .font(.title2.weight(.semibold))
                                .monospacedDigit()
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.15))
                                    Capsule().fill(Color.accentColor)
                                        .frame(width: max(3, geometry.size.width * CGFloat(min(max(totalPct / 100, 0), 1))))
                                }
                            }
                            .frame(height: 8)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        taskTree
                    }
                    if !reports.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: AppLocalization.string("Reports", table: .chat))
                                .font(.headline)
                                .padding(.horizontal, 16)
                            ForEach(reports) { report in
                                reportRow(report)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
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

    private var taskTree: some View {
        let depths = depthsByTask
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(tasks) { task in
                taskRow(task, depth: depths[task.id] ?? 0)
            }
        }
        .padding(.horizontal, 8)
    }

    private func taskRow(_ task: PandoraTimelineTask, depth: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                Task { await toggle(task) }
            } label: {
                Image(systemName: icon(for: task.status))
                    .font(.body)
                    .foregroundStyle(color(for: task.status))
            }
            .buttonStyle(.plain)
            .disabled(busyTask != nil)
            .padding(.leading, CGFloat(depth) * 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title.isEmpty ? task.id : task.title)
                    .font(.subheadline)
                    .strikethrough(task.status == "done")
                if !task.note.isEmpty {
                    Text(verbatim: task.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if task.status != "done" && task.status != "todo" {
                    Text(verbatim: "\(Int((task.progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
    }

    private func reportRow(_ report: PandoraTimelineReport) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: report.layer)
                    .font(.caption2.monospaced().weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                Text(verbatim: report.title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if !report.time.isEmpty {
                    Text(verbatim: report.time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if !report.summary.isEmpty {
                Text(verbatim: report.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var depthsByTask: [String: Int] {
        var parents: [String: String] = [:]
        for task in tasks {
            if let parent = task.parentId, !parent.isEmpty { parents[task.id] = parent }
        }
        var depths: [String: Int] = [:]
        for task in tasks {
            var depth = 0
            var cursor = parents[task.id]
            var guardCount = 0
            while let current = cursor, guardCount < 32 {
                depth += 1
                cursor = parents[current]
                guardCount += 1
            }
            depths[task.id] = depth
        }
        return depths
    }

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
            await reload()
        } catch {
            // Leave the row as it was; the next reload will show the host's answer.
        }
    }

    private func reload() async {
        guard let sid = openChatID, let bridge = appState.dashboardTicketBridge else { return }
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
                    summary: r["summary"] as? String ?? ""
                )
            }
            totalPct = (json["total_progress_pct"] as? NSNumber)?.doubleValue ?? 0
            loadedSession = sid
        } catch {
            // The pandora-ui plugin route isn't there (or the host is away):
            // keep the dock hidden rather than showing an empty timeline.
            if loadedSession == sid && tasks.isEmpty && reports.isEmpty {
                loadedSession = nil
            }
        }
    }
}
