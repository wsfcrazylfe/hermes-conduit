//
//  KnowledgeBaseDocs.swift
//  Pandora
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
    static let foldersPath = "/api/plugins/conduit_push/kb/folders"
    static let uploadPath = "/api/plugins/conduit_push/kb/upload"
    static let assetPath = "/api/plugins/conduit_push/kb/upload/asset"
    static let capability = "kb-docs"
    /// The capability a plugin reports when it can save a shared document
    /// into the vault (GET /kb/folders, POST /kb/upload, POST /kb/upload/asset).
    static let uploadCapability = "kb-upload"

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

    /// The folders a shared document can be saved into, and the largest
    /// file one save takes.
    static func folders(from bridge: DashboardTicketBridge) async throws -> KnowledgeBaseFolderList {
        let json = try await bridge.requestJSON(path: foldersPath, method: "GET")
        let raw = json["folders"] as? [String] ?? []
        let folders = raw.filter(ShareDraftNames.isSafeKnowledgeBaseFolder)
        let maxMegabytes = (json["max_file_megabytes"] as? NSNumber)?.intValue
            ?? ShareDraftSettings.defaultKnowledgeBaseMaxMegabytes
        return KnowledgeBaseFolderList(folders: folders, maxFileMegabytes: max(1, maxMegabytes))
    }

    /// One shared file streamed into the folder's assets folder (POST
    /// /kb/upload/asset): the draft's file is the request's raw body, so a
    /// large document never sits in memory as base64. The answer names the
    /// asset the note embeds.
    static func uploadAsset(
        folder: String,
        name: String,
        file: URL,
        from bridge: DashboardTicketBridge
    ) async throws -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+?=#")
        func query(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        }
        let path = assetPath + "?folder=" + query(folder) + "&name=" + query(name)
        let json = try await bridge.uploadFile(path: path, file: file)
        guard let asset = json["asset"] as? String, !asset.isEmpty else { throw KnowledgeBaseError.unreadable }
        return asset
    }

    /// Writes the note for a shared text and the assets already streamed
    /// into its folder (POST /kb/upload). The host indexes the note with
    /// Clio before it answers, so it is given a minute.
    static func upload(
        folder: String,
        text: String,
        assets: [String],
        from bridge: DashboardTicketBridge
    ) async throws -> KnowledgeBaseSaved {
        let body: [String: Any] = ["folder": folder, "text": text, "assets": assets]
        let json = try await bridge.requestJSON(
            path: uploadPath,
            method: "POST",
            body: body,
            timeoutMilliseconds: 60_000
        )
        guard let note = json["note"] as? String, !note.isEmpty else { throw KnowledgeBaseError.unreadable }
        return KnowledgeBaseSaved(
            note: note,
            folder: json["folder"] as? String ?? folder,
            title: json["title"] as? String ?? "",
            indexed: (json["indexed"] as? Bool) ?? false
        )
    }
}

/// The folders a share can be saved into, as GET /kb/folders names them.
struct KnowledgeBaseFolderList: Equatable {
    let folders: [String]
    let maxFileMegabytes: Int
}

/// What POST /kb/upload made of a shared document.
struct KnowledgeBaseSaved: Equatable {
    let note: String
    let folder: String
    let title: String
    let indexed: Bool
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
