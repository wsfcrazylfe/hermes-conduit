//
//  KnowledgeBasePicker.swift
//  Conduit
//
//  Picks a note from the user's knowledge base (the Obsidian vault on the
//  Hermes host) to attach to the chat's next message. The conduit_push plugin
//  lists the notes and hands one back; the composer stages it as a Markdown
//  file, so the agent reads it like any other attachment.
//

import SwiftUI

struct KnowledgeBasePicker: View {
    let appState: AppState
    /// The note and its Markdown text, once the host has handed it back.
    let onPick: (KnowledgeBaseDoc, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var docs: [KnowledgeBaseDoc] = []
    @State private var query = ""
    @State private var loading = true
    @State private var loadFailed = false
    @State private var readingPath: String?
    @State private var readError: String?

    private var matches: [KnowledgeBaseDoc] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return docs }
        return docs.filter { doc in
            doc.title.localizedCaseInsensitiveContains(wanted)
                || doc.folder.localizedCaseInsensitiveContains(wanted)
                || doc.excerpt.localizedCaseInsensitiveContains(wanted)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(AppLocalization.string("Loading…"))
                } else if loadFailed {
                    VStack(spacing: 10) {
                        Text(AppLocalization.string("Couldn't load the knowledge base.", table: .chat))
                            .scaledFont(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(AppLocalization.string("Try Again")) { Task { await load() } }
                            .scaledFont(.subheadline.weight(.semibold))
                            .tint(.conduitAccent)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if docs.isEmpty {
                    Text(AppLocalization.string("No notes yet", table: .chat))
                        .scaledFont(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(matches) { doc in
                        Button { pick(doc) } label: { row(doc) }
                            .buttonStyle(.plain)
                            .disabled(readingPath != nil)
                            .accessibilityIdentifier("kb.doc.\(doc.path)")
                    }
                    .listStyle(.plain)
                    .overlay {
                        if matches.isEmpty {
                            Text(verbatim: AppLocalization.string("Nothing matches “\(query)”."))
                                .scaledFont(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(AppLocalization.string("Knowledge Base", table: .chat))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: AppLocalization.string("Search notes", table: .chat))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("Cancel")) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let readError {
                    Text(verbatim: readError)
                        .scaledFont(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
        }
        .task { await load() }
    }

    private func row(_ doc: KnowledgeBaseDoc) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: doc.title)
                    .scaledFont(.subheadline.weight(.medium))
                    .lineLimit(1)
                if readingPath == doc.path {
                    ProgressView().controlSize(.mini)
                }
            }
            if let subtitle = subtitle(doc) {
                Text(verbatim: subtitle)
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !doc.excerpt.isEmpty {
                Text(verbatim: doc.excerpt)
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func subtitle(_ doc: KnowledgeBaseDoc) -> String? {
        var parts: [String] = []
        if !doc.folder.isEmpty { parts.append(doc.folder) }
        if let modified = doc.modified {
            parts.append(modified.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func load() async {
        guard let bridge = appState.dashboardTicketBridge else {
            loading = false
            loadFailed = true
            return
        }
        loading = true
        loadFailed = false
        do {
            docs = try await KnowledgeBaseClient.list(from: bridge)
            loading = false
        } catch {
            loading = false
            loadFailed = true
        }
    }

    private func pick(_ doc: KnowledgeBaseDoc) {
        guard readingPath == nil else { return }
        guard let bridge = appState.dashboardTicketBridge else {
            readError = AppLocalization.string("That note couldn't be read.", table: .chat)
            return
        }
        readError = nil
        readingPath = doc.path
        Task {
            defer { readingPath = nil }
            do {
                let text = try await KnowledgeBaseClient.text(of: doc, from: bridge)
                Haptics.selection()
                onPick(doc, text)
                dismiss()
            } catch {
                readError = (error as? LocalizedError)?.errorDescription
                    ?? AppLocalization.string("That note couldn't be read.", table: .chat)
            }
        }
    }
}
