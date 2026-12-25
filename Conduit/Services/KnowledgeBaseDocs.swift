//
//  KnowledgeBaseDocs.swift
//  Conduit
//
//  The notes in the user's knowledge base (the Obsidian vault on the Hermes
//  host), listed and read for the composer's Knowledge Base entry: the picker
//  shows them, and a picked note is attached to the chat as a Markdown file.
//

import Foundation

/// One note in the knowledge base, as GET /kb/docs names it.
struct KnowledgeBaseDoc: Identifiable, Equatable, Hashable {
    /// The note's path inside the vault, which is also its id.
    var path: String
    var title: String
    /// The folder inside the vault, or "" at its root.
    var folder: String
    var modified: Date?
    var bytes: Int
    var excerpt: String

    var id: String { path }

    init?(json: [String: Any]) {
        guard let path = json["path"] as? String, !path.isEmpty else { return nil }
        self.path = path
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = title.isEmpty ? (path as NSString).lastPathComponent : title
        folder = json["folder"] as? String ?? ""
        modified = (json["modified"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        bytes = (json["bytes"] as? NSNumber)?.intValue ?? 0
        excerpt = json["excerpt"] as? String ?? ""
    }
}

/// The host's knowledge base routes (the conduit_push plugin, capability kb-docs).
enum KnowledgeBaseClient {
    static let listPath = "/api/plugins/conduit_push/kb/docs"
    static let docPath = "/api/plugins/conduit_push/kb/doc"
    static let capability = "kb-docs"

    /// Every note in the vault, newest first.
    static func list(from bridge: DashboardTicketBridge) async throws -> [KnowledgeBaseDoc] {
        let json = try await bridge.requestJSON(path: listPath, method: "GET")
        let raw = json["docs"] as? [[String: Any]] ?? []
        return raw.compactMap(KnowledgeBaseDoc.init(json:))
    }

    /// One note's Markdown text.
    static func text(of doc: KnowledgeBaseDoc, from bridge: DashboardTicketBridge) async throws -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+?=#")
        let query = doc.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? doc.path
        let json = try await bridge.requestJSON(path: docPath + "?path=" + query, method: "GET")
        let object = json["doc"] as? [String: Any] ?? [:]
        guard let text = object["text"] as? String else { throw KnowledgeBaseError.unreadable }
        return text
    }
}

enum KnowledgeBaseError: LocalizedError {
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return AppLocalization.string("That note couldn't be read.", table: .chat)
        }
    }
}
