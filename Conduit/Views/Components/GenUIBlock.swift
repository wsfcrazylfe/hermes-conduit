//
//  GenUIBlock.swift
//  Conduit
//
//  Pandora's `::pandora-genui{id="…"}` directive: a structured UI block the
//  genui_emit tool appends to the reply (table / bars / cards / text). The
//  spec lives on the host (`/api/plugins/pandora-ui/genui`, records keyed by
//  id); this draws it natively in the transcript, with a card's `ask` sent
//  back as a user message on tap.
//

import SwiftUI

/// One `genui_emit` spec, decoded from the pandora-ui plugin's record
/// (`{id, ts, session_id, spec: {type, title, …}}`).
struct GenUISpec: Equatable {
    struct BarItem: Equatable, Identifiable {
        let label: String
        let value: Double
        let ask: String?
        var id: String { label + "|" + String(value) }
    }
    struct CardItem: Equatable, Identifiable {
        let title: String
        let value: String
        let hint: String?
        let ask: String?
        var id: String { title + "|" + value }
    }

    let id: String
    let type: String
    let title: String?
    let columns: [String]
    let rows: [[String]]
    let items: [BarItem]
    let cards: [CardItem]
    let body: String

    static func parse(record: [String: Any]) -> GenUISpec? {
        guard let id = record["id"] as? String, !id.isEmpty,
              let spec = record["spec"] as? [String: Any] else { return nil }
        let type = (spec["type"] as? String ?? "").lowercased()
        guard ["table", "bars", "cards", "text"].contains(type) else { return nil }
        func text(_ value: Any?) -> String {
            if let s = value as? String { return s }
            if let n = value as? NSNumber {
                let d = n.doubleValue
                return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
            }
            return value.map { "\($0)" } ?? ""
        }
        let columns = (spec["columns"] as? [Any] ?? []).map { text($0) }
        let rows = (spec["rows"] as? [Any] ?? []).compactMap { $0 as? [Any] }.map { $0.map { text($0) } }
        let items: [BarItem] = (spec["items"] as? [Any] ?? []).compactMap { raw in
            guard let obj = raw as? [String: Any] else { return nil }
            let value = (obj["value"] as? NSNumber)?.doubleValue
                ?? Double(text(obj["value"])) ?? 0
            let ask = (obj["ask"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return BarItem(label: text(obj["label"]), value: value,
                           ask: (ask?.isEmpty ?? true) ? nil : ask)
        }
        let cards: [CardItem] = (spec["cards"] as? [Any] ?? []).compactMap { raw in
            guard let obj = raw as? [String: Any] else { return nil }
            let ask = (obj["ask"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = (obj["hint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return CardItem(title: text(obj["title"]), value: text(obj["value"]),
                            hint: (hint?.isEmpty ?? true) ? nil : hint,
                            ask: (ask?.isEmpty ?? true) ? nil : ask)
        }
        return GenUISpec(id: id, type: type,
                         title: (spec["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                         columns: columns, rows: rows, items: items, cards: cards,
                         body: text(spec["body"]))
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

    @EnvironmentObject private var appState: AppState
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
                    specBody(spec)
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
            if let spec = await GenUISpecs.load(id: id, resolver: gatewayMediaFiles) {
                loaded = (id, spec)
                missed = false
            } else {
                missed = true
            }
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
    private func specBody(_ spec: GenUISpec) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = spec.title, !title.isEmpty {
                Text(verbatim: title).font(.subheadline.weight(.semibold))
            }
            switch spec.type {
            case "table": tableView(spec)
            case "bars": barsView(spec)
            case "cards": cardsView(spec)
            default: textView(spec)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(cardBackground)
        .overlay { cardBorder }
    }

    @ViewBuilder
    private func tableView(_ spec: GenUISpec) -> some View {
        if spec.columns.isEmpty {
            textView(spec)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        ForEach(Array(spec.columns.enumerated()), id: \.offset) { _, column in
                            Text(verbatim: column)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    ForEach(Array(spec.rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(spec.columns.indices), id: \.self) { index in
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

    @ViewBuilder
    private func barsView(_ spec: GenUISpec) -> some View {
        let maxValue = max(spec.items.map { abs($0.value) }.max() ?? 0, 0.0001)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(spec.items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: item.label).font(.caption).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: formatted(item.value)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.15))
                            Capsule().fill(Color.accentColor)
                                .frame(width: max(4, geometry.size.width * CGFloat(min(abs(item.value) / maxValue, 1))))
                        }
                    }
                    .frame(height: 8)
                    if let ask = item.ask { askButton(ask) }
                }
            }
        }
    }

    @ViewBuilder
    private func cardsView(_ spec: GenUISpec) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(spec.cards) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title).font(.caption.weight(.semibold))
                    if !item.value.isEmpty {
                        Text(verbatim: item.value).font(.caption).foregroundStyle(.primary)
                    }
                    if let hint = item.hint {
                        Text(verbatim: hint).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let ask = item.ask {
                        askButton(ask)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func textView(_ spec: GenUISpec) -> some View {
        Text(verbatim: spec.body).font(.footnote).fixedSize(horizontal: false, vertical: true)
    }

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

    private func formatted(_ value: Double) -> String {
        if value == value.rounded() && abs(value) < 1e9 { return String(Int(value)) }
        return String(format: "%.1f", value)
    }
}
