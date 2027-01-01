//
//  GenUIBlock.swift
//  Pandora
//
//  Pandora's `::pandora-genui{id="…"}` directive: a structured UI block the
//  genui_emit tool appends to the reply. Besides the first four kinds (table /
//  bars / cards / text) it draws the wider block set (chart, kpis, timeline,
//  list, checklist, progress, … and the containers that hold them). The spec
//  lives on the host (`/api/plugins/pandora-ui/genui`, records keyed by id);
//  this draws it natively in the transcript, with an item's `ask` sent back as
//  a user message on tap.
//

import SwiftUI

/// One `genui_emit` spec, decoded from the pandora-ui plugin's record
/// (`{id, ts, session_id, spec: {type, title, …}}`). Kept raw so every block
/// type the plugin accepts can be drawn, nested ones included.
struct GenUISpec {
    let id: String
    let type: String
    let raw: [String: Any]

    static func parse(record: [String: Any]) -> GenUISpec? {
        guard let id = record["id"] as? String, !id.isEmpty,
              let spec = record["spec"] as? [String: Any] else { return nil }
        let type = (spec["type"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !type.isEmpty else { return nil }
        return GenUISpec(id: id, type: type, raw: spec)
    }
}

/// Specs already read this launch, so a block scrolled back into view does
/// not ask again. A miss is kept for a while: the plugin may be installed
/// later or the network may come back.
@MainActor
enum GenUISpecs {
    private enum Entry {
        case found(GenUISpec)
        case missing(Date)
    }
    private static var entries: [String: Entry] = [:]
    static let retryInterval: TimeInterval = 120

    static func cached(_ id: String) -> GenUISpec? {
        if case .found(let spec) = entries[id] { return spec }
        return nil
    }

    static func load(id: String, resolver: GatewayMediaDataURLResolver?) async -> GenUISpec? {
        if case .found(let spec) = entries[id] { return spec }
        if case .missing(let since) = entries[id], Date().timeIntervalSince(since) < retryInterval {
            return nil
        }
        guard let resolver else { return nil }
        let read = await resolver.pluginRead(path: "/api/plugins/pandora-ui/genui?limit=200")
        guard case .json(let json) = read else {
            if case .failed = read { entries[id] = .missing(Date()) }
            return nil
        }
        let records = (json["specs"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        for record in records where (record["id"] as? String) == id {
            if let spec = GenUISpec.parse(record: record) {
                entries[id] = .found(spec)
                return spec
            }
        }
        entries[id] = .missing(Date())
        return nil
    }
}

/// The block in the reply.
struct GenUIBlock: View {
    let card: DesktopCardDirective

    @Environment(\.gatewayMediaFiles) private var gatewayMediaFiles
    @State private var loaded: (id: String, spec: GenUISpec)?
    @State private var missed = false

    private var directiveID: String? {
        card.attributes["id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if let id = directiveID {
                if let spec = (loaded?.id == id ? loaded?.spec : nil) ?? GenUISpecs.cached(id) {
                    specCard(spec)
                } else if missed {
                    fallback
                } else {
                    loading
                }
            } else {
                fallback
            }
        }
        .task(id: card) {
            guard let id = directiveID, GenUISpecs.cached(id) == nil else { return }
            // 冷启动或刚切回时 dashboard 桥可能还没连上，pluginRead 返回 notReady
            // 而不是失败；此前一次取不到就把 missed 置真，桥就绪后也不会再取，卡片
            // 会一直停在占位。桥未就绪时做有限次退避重试；桥在却仍取不到（404 /
            // 缺 spec）则交给 missing 缓存，不空转。
            for attempt in 0..<16 {
                if let spec = await GenUISpecs.load(id: id, resolver: gatewayMediaFiles) {
                    loaded = (id, spec)
                    missed = false
                    return
                }
                if Task.isCancelled { return }
                if gatewayMediaFiles?.connectedDashboardBridge != nil { break }
                let seconds = min(0.3 * pow(2.0, Double(min(attempt, 4))), 4.0)
                try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            }
            missed = true
        }
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(verbatim: "GenUI").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(cardBackground)
    }

    private var fallback: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.on.rectangle")
            Text(verbatim: "GenUI").font(.caption.monospaced().weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(12)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.055))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.20), lineWidth: 1)
    }

    @ViewBuilder
    private func specCard(_ spec: GenUISpec) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = spec.raw["title"] as? String, !title.isEmpty {
                Text(verbatim: title).font(.subheadline.weight(.semibold))
            }
            GenUINode(spec: spec.raw, depth: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(cardBackground)
        .overlay { cardBorder }
    }
}

// MARK: - Reading helpers

private func guStr(_ value: Any?) -> String {
    if let s = value as? String { return s }
    if let n = value as? NSNumber {
        let d = n.doubleValue
        return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(round(d * 100) / 100)
    }
    return value.map { "\($0)" } ?? ""
}

private func guNum(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
    return nil
}

private func guDicts(_ value: Any?) -> [[String: Any]] {
    (value as? [Any] ?? []).compactMap { $0 as? [String: Any] }
}

private func guTrimmed(_ value: Any?) -> String? {
    guard let s = value as? String else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
}

private func guFormatted(_ value: Double) -> String {
    if value == value.rounded() && abs(value) < 1e9 { return String(Int(value)) }
    return String(format: "%.1f", value)
}

// MARK: - One block, nested blocks included

/// Draws one genui block from its raw spec, recursing into containers
/// (`row` / `section` / `grid` / `columns` / `tabs`).
struct GenUINode: View {
    let spec: [String: Any]
    let depth: Int

    @EnvironmentObject private var appState: AppState

    var body: some View {
        node(spec)
    }

    private func node(_ s: [String: Any]) -> AnyView {
        let type = guStr(s["type"]).lowercased()
        switch type {
        case "text", "note", "caption", "include": return AnyView(textView(s))
        case "heading": return AnyView(headingView(s))
        case "divider": return AnyView(Divider())
        case "badge": return AnyView(badgeView(s))
        case "callout": return AnyView(calloutView(s))
        case "source": return AnyView(sourceView(s))
        case "table": return AnyView(tableView(s))
        case "bars": return AnyView(barsView(s))
        case "bar": return AnyView(singleBarView(s))
        case "cards", "tiles": return AnyView(cardsView(s))
        case "kpis": return AnyView(kpisView(s))
        case "stat": return AnyView(statView(s))
        case "progress": return AnyView(progressView(s))
        case "streak": return AnyView(streakView(s))
        case "list": return AnyView(listView(s))
        case "timeline": return AnyView(timelineView(s))
        case "checklist": return AnyView(checklistView(s))
        case "calendar": return AnyView(calendarView(s))
        case "upnext": return AnyView(upnextView(s))
        case "weather": return AnyView(weatherView(s))
        case "flip": return AnyView(flipView(s))
        case "heatmap": return AnyView(heatmapView(s))
        case "images", "image": return AnyView(imagesView(s))
        case "actions": return AnyView(actionsView(s))
        case "button": return AnyView(buttonView(s))
        case "form": return AnyView(formView(s))
        case "calculator", "simulate": return AnyView(calculatorView(s))
        case "flow", "steps", "layers": return AnyView(stepsView(s))
        case "chart": return AnyView(chartView(s))
        case "tabs": return AnyView(GenUITabs(tabs: guDicts(s["tabs"]).isEmpty ? guDicts(s["items"]) : guDicts(s["tabs"]), depth: depth))
        case "link": return AnyView(linkView(s))
        default:
            if s["blocks"] != nil || s["children"] != nil {
                return AnyView(containerView(s))
            }
            return AnyView(textView(s))
        }
    }

    // MARK: Text & atoms

    private func textView(_ s: [String: Any]) -> some View {
        Text(verbatim: guTrimmed(s["text"]) ?? guTrimmed(s["body"]) ?? guTrimmed(s["title"]) ?? "")
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func headingView(_ s: [String: Any]) -> some View {
        Text(verbatim: guTrimmed(s["text"]) ?? guTrimmed(s["title"]) ?? "")
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func badgeView(_ s: [String: Any]) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: guTrimmed(s["text"]) ?? guTrimmed(s["label"]) ?? "")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
            if let ask = guTrimmed(s["ask"]) { askButton(ask) }
        }
    }

    private func linkView(_ s: [String: Any]) -> some View {
        let title = guTrimmed(s["title"]) ?? guTrimmed(s["text"]) ?? guTrimmed(s["url"]) ?? ""
        let url = guTrimmed(s["url"]) ?? ""
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).font(.footnote.weight(.semibold))
            if !url.isEmpty, url != title {
                Text(verbatim: url).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func calloutView(_ s: [String: Any]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: calloutIcon(guStr(s["tone"])))
                .font(.caption.weight(.semibold))
                .foregroundStyle(calloutTint(guStr(s["tone"])))
            VStack(alignment: .leading, spacing: 2) {
                if let title = guTrimmed(s["title"]) ?? guTrimmed(s["text"]) {
                    Text(verbatim: title).font(.caption.weight(.semibold))
                }
                if let body = guTrimmed(s["body"]) {
                    Text(verbatim: body).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(calloutTint(guStr(s["tone"])).opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func calloutIcon(_ tone: String) -> String {
        switch tone.lowercased() {
        case "warn", "warning": return "exclamationmark.triangle.fill"
        case "good", "success": return "checkmark.circle.fill"
        case "bad", "error", "danger": return "xmark.octagon.fill"
        default: return "info.circle.fill"
        }
    }

    private func calloutTint(_ tone: String) -> Color {
        switch tone.lowercased() {
        case "warn", "warning": return .orange
        case "good", "success": return .green
        case "bad", "error", "danger": return .red
        default: return .accentColor
        }
    }

    private func sourceView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 4) {
            if let text = guTrimmed(s["text"]) {
                Text(verbatim: text).font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 4) {
                    Image(systemName: "link").font(.caption2)
                    Text(verbatim: guTrimmed(item["title"]) ?? guTrimmed(item["url"]) ?? "")
                        .font(.caption2).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Collections

    private func tableView(_ s: [String: Any]) -> some View {
        let columns = (s["columns"] as? [Any] ?? []).map { guStr($0) }
        let rows = (s["rows"] as? [Any] ?? []).compactMap { $0 as? [Any] }.map { $0.map { guStr($0) } }
        return Group {
            if columns.isEmpty {
                textView(s)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        GridRow {
                            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                                Text(verbatim: column)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            GridRow {
                                ForEach(Array(columns.indices), id: \.self) { index in
                                    Text(verbatim: index < row.count ? row[index] : "")
                                        .font(.caption)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func barsView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        let maxValue = max(items.compactMap { guNum($0["value"]) }.map { abs($0) }.max() ?? 0, 0.0001)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: guStr(item["label"])).font(.caption).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: guFormatted(guNum(item["value"]) ?? 0))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.15))
                            Capsule().fill(Color.accentColor)
                                .frame(width: max(4, geometry.size.width * CGFloat(min(abs(guNum(item["value"]) ?? 0) / maxValue, 1))))
                        }
                    }
                    .frame(height: 8)
                    if let ask = guTrimmed(item["ask"]) { askButton(ask) }
                }
            }
        }
    }

    private func singleBarView(_ s: [String: Any]) -> some View {
        let value = guNum(s["value"]) ?? 0
        let maximum = max(guNum(s["max"]) ?? 100, 0.0001)
        return VStack(alignment: .leading, spacing: 4) {
            if let label = guTrimmed(s["label"]) {
                Text(verbatim: label).font(.caption)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(4, geometry.size.width * CGFloat(min(abs(value / maximum), 1))))
                }
            }
            .frame(height: 8)
        }
    }

    private func cardsView(_ s: [String: Any]) -> some View {
        let cards = guDicts(s["cards"]).isEmpty ? guDicts(s["items"]) : guDicts(s["cards"])
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: guStr(item["title"])).font(.caption.weight(.semibold))
                    if !guStr(item["value"]).isEmpty {
                        Text(verbatim: guStr(item["value"])).font(.caption).foregroundStyle(.primary)
                    }
                    if let hint = guTrimmed(item["hint"]) {
                        Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let ask = guTrimmed(item["ask"]) { askButton(ask) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private func kpisView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"]).isEmpty ? guDicts(s["kpis"]) : guDicts(s["items"])
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: guStr(item["label"])).font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim: guStr(item["value"])).font(.title3.monospacedDigit().weight(.semibold))
                    if let delta = guTrimmed(item["delta"]) ?? guTrimmed(item["change"]) {
                        Text(verbatim: delta).font(.caption2)
                            .foregroundStyle(delta.hasPrefix("-") ? Color.red : Color.green)
                    }
                    if let hint = guTrimmed(item["hint"]) {
                        Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private func statView(_ s: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: guTrimmed(s["label"]) ?? "").font(.caption2).foregroundStyle(.secondary)
            Text(verbatim: guStr(s["value"])).font(.title2.monospacedDigit().weight(.semibold))
            if let hint = guTrimmed(s["hint"]) {
                Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func progressView(_ s: [String: Any]) -> some View {
        let value = guNum(s["value"]) ?? 0
        let maximum = max(guNum(s["max"]) ?? 100, 0.0001)
        let fraction = max(0, min(1, value / maximum))
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let label = guTrimmed(s["label"]) { Text(verbatim: label).font(.caption) }
                Spacer(minLength: 8)
                Text(verbatim: "\(Int((fraction * 100).rounded()))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.accentColor).frame(width: max(4, geometry.size.width * CGFloat(fraction)))
                }
            }
            .frame(height: 8)
            if let hint = guTrimmed(s["hint"]) {
                Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func streakView(_ s: [String: Any]) -> some View {
        let days = Int(guNum(s["days"]) ?? guNum(s["value"]) ?? 0)
        return VStack(alignment: .leading, spacing: 4) {
            if let label = guTrimmed(s["label"]) { Text(verbatim: label).font(.caption.weight(.semibold)) }
            HStack(spacing: 6) {
                Image(systemName: "flame.fill").foregroundStyle(.orange)
                Text(verbatim: "\(days) 天").font(.caption)
                if let hint = guTrimmed(s["hint"]) {
                    Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func listView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    if let icon = guTrimmed(item["icon"]) {
                        Image(systemName: icon).font(.caption).foregroundStyle(.secondary).frame(width: 16)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: guTrimmed(item["title"]) ?? guTrimmed(item["label"]) ?? "")
                            .font(.caption.weight(.semibold))
                        if let subtitle = guTrimmed(item["subtitle"]) ?? guTrimmed(item["hint"]) {
                            Text(verbatim: subtitle).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    if let value = guTrimmed(item["value"]) ?? guTrimmed(item["text"]) {
                        Text(verbatim: value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if let badge = guTrimmed(item["badge"]) {
                        Text(verbatim: badge).font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    if let ask = guTrimmed(item["ask"]) { askButton(ask) }
                }
            }
        }
    }

    private func timelineView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: guTrimmed(item["time"]) ?? "")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: guTrimmed(item["title"]) ?? guTrimmed(item["label"]) ?? "")
                            .font(.caption.weight(.semibold))
                        if let detail = guTrimmed(item["detail"]) ?? guTrimmed(item["subtitle"]) {
                            Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func checklistView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let done = (item["done"] as? Bool) ?? (item["checked"] as? Bool) ?? false
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.caption)
                        .foregroundStyle(done ? Color.green : Color.secondary)
                    Text(verbatim: guTrimmed(item["text"]) ?? guTrimmed(item["title"]) ?? "")
                        .font(.caption)
                        .strikethrough(done)
                }
            }
        }
    }

    private func calendarView(_ s: [String: Any]) -> some View {
        let days = guDicts(s["days"]).isEmpty ? guDicts(s["items"]) : guDicts(s["days"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: guTrimmed(day["date"]) ?? guTrimmed(day["title"]) ?? "")
                        .font(.caption.weight(.semibold))
                        .frame(width: 72, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(guDicts(day["items"]).enumerated()), id: \.offset) { _, item in
                            Text(verbatim: guTrimmed(item["title"]) ?? guTrimmed(item["text"]) ?? "")
                                .font(.caption2)
                        }
                        if let label = guTrimmed(day["text"]) ?? guTrimmed(day["label"]) {
                            Text(verbatim: label).font(.caption2)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func upnextView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    if let when = guTrimmed(item["when"]) ?? guTrimmed(item["time"]) {
                        Text(verbatim: when).font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary).frame(width: 54, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: guTrimmed(item["title"]) ?? "").font(.caption.weight(.semibold))
                        if let detail = guTrimmed(item["detail"]) ?? guTrimmed(item["subtitle"]) {
                            Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func weatherView(_ s: [String: Any]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "cloud.sun.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: guTrimmed(s["place"]) ?? guTrimmed(s["title"]) ?? "")
                    .font(.caption.weight(.semibold))
                if let condition = guTrimmed(s["condition"]) {
                    Text(verbatim: condition).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(verbatim: guStr(s["temp"])).font(.title3.monospacedDigit())
        }
    }

    private func flipView(_ s: [String: Any]) -> some View {
        let cards = guDicts(s["cards"]).isEmpty ? guDicts(s["items"]) : guDicts(s["cards"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: guTrimmed(card["front"]) ?? guTrimmed(card["title"]) ?? "")
                        .font(.caption.weight(.semibold))
                    if let back = guTrimmed(card["back"]) ?? guTrimmed(card["text"]) {
                        Text(verbatim: back).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private func heatmapView(_ s: [String: Any]) -> some View {
        let values = (s["values"] as? [Any] ?? []).compactMap { $0 as? [Any] }.map { $0.compactMap { guNum($0) } }
        let flat = values.flatMap { $0 }
        let maxValue = max(flat.max() ?? 1, 0.0001)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 2) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, value in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.12 + 0.75 * min(1, abs(value) / maxValue)))
                            .frame(height: 12)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func imagesView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"]).isEmpty ? guDicts(s["images"]) : guDicts(s["items"])
        if items.isEmpty, let single = guTrimmed(s["url"]) {
            return AnyView(remoteImage(url: single, caption: guTrimmed(s["caption"])))
        }
        return AnyView(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        remoteImage(url: guTrimmed(item["url"]) ?? guTrimmed(item["src"]) ?? "",
                                    caption: guTrimmed(item["caption"]) ?? guTrimmed(item["title"]))
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func remoteImage(url: String, caption: String?) -> some View {
        if let parsed = URL(string: url) {
            VStack(alignment: .leading, spacing: 3) {
                AsyncImage(url: parsed) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .failure: Color.secondary.opacity(0.15)
                    default: ProgressView()
                    }
                }
                .frame(width: 140, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                if let caption {
                    Text(verbatim: caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    // MARK: Interactive

    private func actionsView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"]).isEmpty ? guDicts(s["actions"]) : guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let ask = guTrimmed(item["ask"]) ?? guTrimmed(item["label"]) {
                    Button {
                        Task { _ = await appState.sendMessage(ask) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: guTrimmed(item["label"]) ?? ask).font(.caption)
                            Image(systemName: "arrow.up.circle").font(.caption)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func buttonView(_ s: [String: Any]) -> some View {
        let label = guTrimmed(s["label"]) ?? guTrimmed(s["text"]) ?? "→"
        let ask = guTrimmed(s["ask"]) ?? label
        return Button {
            Task { _ = await appState.sendMessage(ask) }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: label).font(.caption.weight(.semibold))
                Image(systemName: "arrow.up.circle").font(.caption)
            }
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
    }

    private func formView(_ s: [String: Any]) -> some View {
        let fields = guDicts(s["fields"]).isEmpty ? guDicts(s["items"]) : guDicts(s["fields"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                HStack(spacing: 6) {
                    Text(verbatim: guTrimmed(field["label"]) ?? guTrimmed(field["name"]) ?? "")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let placeholder = guTrimmed(field["placeholder"]) ?? guTrimmed(field["hint"]) {
                        Text(verbatim: placeholder).font(.caption2)
                    }
                }
            }
            if let ask = guTrimmed(s["submit"]) ?? guTrimmed(s["ask"]) { askButton(ask) }
        }
    }

    private func calculatorView(_ s: [String: Any]) -> some View {
        let inputs = guDicts(s["inputs"]).isEmpty ? guDicts(s["items"]) : guDicts(s["inputs"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(inputs.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(verbatim: guTrimmed(item["label"]) ?? guTrimmed(item["name"]) ?? "").font(.caption)
                    Spacer(minLength: 8)
                    let unit = guStr(item["unit"])
                    Text(verbatim: guStr(item["value"]) + (unit.isEmpty ? "" : " " + unit))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let ask = guTrimmed(s["ask"]) { askButton(ask) }
        }
    }

    private func stepsView(_ s: [String: Any]) -> some View {
        let items = guDicts(s["items"]).isEmpty ? guDicts(s["steps"]) : guDicts(s["items"])
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 6) {
                    Text(verbatim: "\(index + 1)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .frame(width: 16, height: 16)
                        .background(Color.accentColor.opacity(0.15), in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: guTrimmed(item["title"]) ?? guTrimmed(item["name"]) ?? guTrimmed(item["label"]) ?? "")
                            .font(.caption.weight(.semibold))
                        if let detail = guTrimmed(item["detail"]) ?? guTrimmed(item["text"]) ?? guTrimmed(item["subtitle"]) {
                            Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Containers

    private func containerView(_ s: [String: Any]) -> some View {
        let children = guDicts(s["blocks"]).isEmpty ? guDicts(s["children"]) : guDicts(s["blocks"])
        return VStack(alignment: .leading, spacing: 8) {
            if let heading = guTrimmed(s["title"]) ?? guTrimmed(s["heading"]) {
                Text(verbatim: heading).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                GenUINode(spec: child, depth: depth + 1)
            }
        }
    }

    // MARK: Chart

    private func chartView(_ s: [String: Any]) -> some View {
        let kind = guStr(s["kind"]).lowercased()
        let labels = (s["labels"] as? [Any] ?? []).map { guStr($0) }
        var series: [(name: String, values: [Double])] = guDicts(s["series"]).map { item in
            (name: guStr(item["name"]).isEmpty ? guStr(item["label"]) : guStr(item["name"]),
             values: (item["values"] as? [Any] ?? []).compactMap { guNum($0) })
        }
        if series.isEmpty {
            let values = (s["values"] as? [Any] ?? []).compactMap { guNum($0) }
            if !values.isEmpty { series = [(name: guStr(s["name"]), values: values)] }
        }
        let usable = series.filter { !$0.values.isEmpty }
        if kind == "pie" || kind == "donut" {
            return AnyView(pieChart(values: usable.first?.values ?? [], labels: labels, donut: kind == "donut"))
        }
        if kind == "line" || kind == "area" || kind == "scatter" {
            return AnyView(lineChart(series: usable, labels: labels, area: kind == "area", scatter: kind == "scatter"))
        }
        return AnyView(columnChart(series: usable, labels: labels, stacked: kind == "stacked"))
    }

    private func columnChart(series: [(name: String, values: [Double])], labels: [String], stacked: Bool) -> some View {
        let count = series.first?.values.count ?? 0
        let all = series.flatMap { $0.values }
        let maxValue = max(all.max() ?? 1, 0.0001)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<count, id: \.self) { index in
                    VStack(spacing: 3) {
                        GeometryReader { geometry in
                            ZStack(alignment: .bottom) {
                                if stacked {
                                    VStack(spacing: 1) {
                                        ForEach(Array(series.indices.reversed()), id: \.self) { sIdx in
                                            let value = sIdx < series[sIdx].values.count ? series[sIdx].values[index] : 0
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(chartColor(sIdx))
                                                .frame(height: max(1, geometry.size.height * CGFloat(abs(value) / maxValue)))
                                        }
                                    }
                                } else {
                                    HStack(alignment: .bottom, spacing: 1) {
                                        ForEach(Array(series.indices), id: \.self) { sIdx in
                                            let value = sIdx < series[sIdx].values.count ? series[sIdx].values[index] : 0
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(chartColor(sIdx))
                                                .frame(height: max(1, geometry.size.height * CGFloat(abs(value) / maxValue)))
                                        }
                                    }
                                }
                            }
                        }
                        .frame(height: 90)
                        if index < labels.count {
                            Text(verbatim: labels[index]).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            if series.count > 1 {
                chartLegend(series)
            }
        }
    }

    private func lineChart(series: [(name: String, values: [Double])], labels: [String], area: Bool, scatter: Bool) -> some View {
        let all = series.flatMap { $0.values }
        let maxValue = max(all.max() ?? 1, 0.0001)
        let minValue = min(all.min() ?? 0, 0)
        let span = max(maxValue - minValue, 0.0001)
        return VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in
                for (sIdx, line) in series.enumerated() {
                    let values = line.values
                    if values.isEmpty { continue }
                    var points: [CGPoint] = []
                    for (i, value) in values.enumerated() {
                        let x = values.count == 1 ? size.width / 2 : size.width * CGFloat(i) / CGFloat(values.count - 1)
                        let y = size.height * CGFloat(1 - (value - minValue) / span)
                        points.append(CGPoint(x: x, y: y))
                    }
                    if scatter {
                        for p in points {
                            context.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(chartColor(sIdx)))
                        }
                    } else {
                        var path = Path()
                        path.move(to: points[0])
                        for p in points.dropFirst() { path.addLine(to: p) }
                        if area {
                            var filled = path
                            filled.addLine(to: CGPoint(x: points.last?.x ?? 0, y: size.height))
                            filled.addLine(to: CGPoint(x: points.first?.x ?? 0, y: size.height))
                            filled.closeSubpath()
                            context.fill(filled, with: .color(chartColor(sIdx).opacity(0.18)))
                        }
                        context.stroke(path, with: .color(chartColor(sIdx)), lineWidth: 2)
                    }
                }
            }
            .frame(height: 110)
            if !labels.isEmpty {
                HStack {
                    Text(verbatim: labels.first ?? "").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: labels.last ?? "").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if series.count > 1 {
                chartLegend(series)
            }
        }
    }

    private func chartLegend(_ series: [(name: String, values: [Double])]) -> some View {
        HStack(spacing: 10) {
            ForEach(Array(series.indices), id: \.self) { sIdx in
                HStack(spacing: 4) {
                    Circle().fill(chartColor(sIdx)).frame(width: 7, height: 7)
                    Text(verbatim: series[sIdx].name).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func pieChart(values: [Double], labels: [String], donut: Bool) -> some View {
        let total = max(values.reduce(0) { $0 + abs($1) }, 0.0001)
        var start = Angle.degrees(-90)
        var slices: [(start: Angle, end: Angle, index: Int)] = []
        for (i, value) in values.enumerated() {
            let sweep = Angle.degrees(360 * abs(value) / total)
            slices.append((start, start + sweep, i))
            start = start + sweep
        }
        return VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                let radius = min(size.width, size.height) / 2
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for slice in slices {
                    var path = Path()
                    path.move(to: center)
                    path.addArc(center: center, radius: radius, startAngle: slice.start, endAngle: slice.end, clockwise: false)
                    path.closeSubpath()
                    context.fill(path, with: .color(chartColor(slice.index)))
                }
                if donut {
                    let d = radius * 1.1
                    let hole = Path(ellipseIn: CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d))
                    context.fill(hole, with: .color(Color(.systemBackground)))
                }
            }
            .frame(width: 140, height: 140)
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    HStack(spacing: 5) {
                        Circle().fill(chartColor(index)).frame(width: 7, height: 7)
                        Text(verbatim: index < labels.count ? labels[index] : "\(index + 1)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(verbatim: "\(Int((abs(value) / total * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                    }
                }
            }
        }
    }

    private func chartColor(_ index: Int) -> Color {
        let palette: [Color] = [.accentColor, .orange, .green, .blue, .purple, .pink, .teal, .yellow]
        return palette[index % palette.count]
    }

    // MARK: Shared

    private func askButton(_ ask: String) -> some View {
        Button {
            Task { _ = await appState.sendMessage(ask) }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: ask).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                Image(systemName: "arrow.up.circle").font(.caption)
            }
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
    }
}

/// `tabs`: a selectable header row and the chosen tab's blocks.
private struct GenUITabs: View {
    let tabs: [[String: Any]]
    let depth: Int
    @State private var selection = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if tabs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                            Button {
                                selection = index
                            } label: {
                                Text(verbatim: guTrimmed(tab["label"]) ?? guTrimmed(tab["title"]) ?? "\(index + 1)")
                                    .font(.caption2.weight(selection == index ? .semibold : .regular))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(selection == index ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if selection < tabs.count {
                let chosen = tabs[selection]
                let children = guDicts(chosen["blocks"]).isEmpty ? guDicts(chosen["children"]) : guDicts(chosen["blocks"])
                if children.isEmpty {
                    Text(verbatim: guTrimmed(chosen["text"]) ?? guTrimmed(chosen["body"]) ?? "")
                        .font(.footnote)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                            GenUINode(spec: child, depth: depth + 1)
                        }
                    }
                }
            }
        }
    }
}
