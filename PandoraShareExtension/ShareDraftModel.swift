//
//  ShareDraftModel.swift
//  PandoraShareExtension
//
//  What the share sheet shows and does: read the share into a staging
//  folder, pick where it goes, then write the draft for Pandora.
//

import Foundation
import UserNotifications

@MainActor
final class ShareDraftModel: ObservableObject {
    enum Outcome { case saved, cancelled }

    enum Phase: Equatable {
        case collecting
        case ready
        case saving
        case saved
        case failed(String)
    }

    @Published private(set) var phase: Phase = .collecting
    @Published private(set) var collection = ShareDraftCollection(text: "", attachments: [], problems: [])
    @Published private(set) var workspaceID: WidgetWorkspaceID?
    @Published var target: ShareDraftTarget = .newChat
    /// What Hermes should do with it: chat about it (the draft waits in
    /// the composer), sort it out or remember it (sent in a new chat once
    /// Pandora opens), or save it into the knowledge base.
    @Published var action: ShareDraftAction = .chat {
        didSet {
            guard action.savesToKnowledgeBase, knowledgeBaseFolder == nil else { return }
            knowledgeBaseFolder = defaultKnowledgeBaseFolder
        }
    }
    /// Whether a notification will take the user back to Pandora.
    @Published private(set) var notifiesWhenSaved = false
    /// The knowledge base folders Pandora last published, and the folder
    /// the user picked to save into.
    let knowledgeBaseEnabled: Bool
    let knowledgeBaseFolders: [String]
    let knowledgeBaseMaxBytes: Int64
    @Published var knowledgeBaseFolder: String?
    var onFinish: ((Outcome) -> Void)?

    let snapshot: WidgetSnapshot?
    let fileByteLimit: Int64
    let composerLimitMegabytes: Int?
    private let inbox: ShareDraftInbox?
    private let settingsDefaults: UserDefaults?
    private var staging: ShareDraftStagingFolder?

    init(
        snapshot: WidgetSnapshot?,
        inbox: ShareDraftInbox?,
        composerLimitMegabytes: Int?,
        shareDefaults: UserDefaults? = ShareDraftSettings.groupDefaults
    ) {
        self.snapshot = snapshot
        self.inbox = inbox
        self.composerLimitMegabytes = composerLimitMegabytes
        self.settingsDefaults = shareDefaults
        let kbEnabled = ShareDraftSettings.knowledgeBaseEnabled(from: shareDefaults)
        let kbMaxBytes = Int64(ShareDraftSettings.knowledgeBaseMaxMegabytes(from: shareDefaults)) * 1024 * 1024
        knowledgeBaseEnabled = kbEnabled
        knowledgeBaseFolders = ShareDraftSettings.knowledgeBaseFolders(from: shareDefaults)
        knowledgeBaseMaxBytes = kbMaxBytes
        knowledgeBaseFolder = nil
        let chatLimitBytes = ShareDraftLimits.fileByteLimit(composerMegabytes: composerLimitMegabytes)
        // A knowledge base save streams its file to disk, so it isn't held
        // to the composer's (chat) limit.
        fileByteLimit = kbEnabled
            ? max(chatLimitBytes, min(kbMaxBytes, Int64(ShareDraftLimits.maximumFileMegabytes) * 1024 * 1024))
            : chatLimitBytes
        AppLocalization.adopt(appLanguage: snapshot?.appLanguage)
        let workspaces = snapshot?.workspaces ?? []
        if let current = snapshot?.currentWorkspaceID, workspaces.contains(where: { $0.id == current }) {
            workspaceID = current
        } else {
            workspaceID = workspaces.first?.id
        }
        knowledgeBaseFolder = defaultKnowledgeBaseFolder
    }

    var workspaces: [WidgetWorkspaceSnapshot] { snapshot?.workspaces ?? [] }
    var workspace: WidgetWorkspaceSnapshot? { workspaces.first { $0.id == workspaceID } }
    var chats: [WidgetConversationChoice] { workspace?.choices ?? [] }

    /// The actions the sheet offers: the knowledge base one only when the
    /// host serves it (kb-upload).
    var actions: [ShareDraftAction] {
        ShareDraftAction.allCases.filter { knowledgeBaseEnabled || !$0.savesToKnowledgeBase }
    }

    /// The folder the next save starts in: the one last saved into while it
    /// is still there, else the only folder there is.
    var defaultKnowledgeBaseFolder: String? {
        if let last = ShareDraftSettings.knowledgeBaseLastFolder(from: settingsDefaults),
           knowledgeBaseFolders.contains(last) {
            return last
        }
        return knowledgeBaseFolders.count == 1 ? knowledgeBaseFolders[0] : nil
    }

    func selectWorkspace(_ id: WidgetWorkspaceID) {
        guard id != workspaceID else { return }
        workspaceID = id
        // A chat from the other workspace can't come along.
        target = .newChat
    }

    deinit {
        if let staging { inbox?.discard(staging) }
    }

    func collect(_ items: [NSExtensionItem]) async {
        guard !Task.isCancelled else { return }
        guard let inbox else {
            phase = .failed(AppLocalization.string("Pandora can't keep shared drafts on this device."))
            return
        }
        let staging: ShareDraftStagingFolder
        do {
            staging = try inbox.beginStaging()
        } catch {
            phase = .failed(AppLocalization.string("Pandora couldn't save the draft. Share it again."))
            return
        }
        self.staging = staging
        let collected = await ShareDraftCollector(staging: staging, fileByteLimit: fileByteLimit).collect(items)
        if Task.isCancelled {
            discardStaging()
            return
        }
        // Known before Add can be tapped. Quiet (provisional) notifications
        // show no banner to tap, so they aren't promised.
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if Task.isCancelled {
            discardStaging()
            return
        }
        notifiesWhenSaved = settings.authorizationStatus == .authorized
        collection = collected
        if collected.isEmpty {
            discardStaging()
            phase = .failed(AppLocalization.string("There's nothing here Pandora can add to a chat."))
        } else {
            phase = .ready
        }
    }

    func save() {
        guard phase == .ready, let inbox, let staging else { return }
        if let problem = knowledgeBaseProblem() {
            phase = .failed(problem)
            return
        }
        phase = .saving
        let savesToKnowledgeBase = action.savesToKnowledgeBase
        let envelope = ShareDraftEnvelope(
            createdAt: Date(),
            workspace: savesToKnowledgeBase ? nil : workspace?.id,
            target: workspace == nil || action.sendsOnPickup || savesToKnowledgeBase ? .newChat : target,
            text: collection.text,
            attachments: collection.attachments,
            action: action,
            knowledgeBaseFolder: savesToKnowledgeBase ? knowledgeBaseFolder : nil
        )
        if savesToKnowledgeBase, let folder = knowledgeBaseFolder {
            ShareDraftSettings.rememberKnowledgeBaseFolder(folder, in: settingsDefaults)
        }
        do {
            try inbox.commit(envelope, from: staging)
        } catch {
            discardStaging()
            phase = .failed(AppLocalization.string("Pandora couldn't save the draft. Share it again."))
            return
        }
        self.staging = nil
        // A Pandora already on screen (side by side on iPad) picks it up now.
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(ShareDraftInbox.stagedNotificationName as CFString),
            nil, nil, true
        )
        if notifiesWhenSaved {
            Task { [weak self] in
                await self?.postReadyNotification(for: envelope)
                self?.phase = .saved
            }
        } else {
            phase = .saved
        }
    }

    func done() {
        onFinish?(.saved)
    }

    func discardStaging() {
        if let staging { inbox?.discard(staging) }
        staging = nil
    }

    func cancel() {
        discardStaging()
        onFinish?(.cancelled)
    }

    /// Why a knowledge base save can't go ahead, or nil when it can: a
    /// folder is picked, and what was shared fits what /kb/upload takes.
    private func knowledgeBaseProblem() -> String? {
        guard action.savesToKnowledgeBase else { return nil }
        guard knowledgeBaseFolder != nil else {
            return AppLocalization.string("Pick a folder in the knowledge base.")
        }
        let total = collection.attachments.reduce(Int64(0)) { $0 + $1.byteCount }
        guard total <= knowledgeBaseMaxBytes else {
            let limit = ByteCountFormatter.string(fromByteCount: knowledgeBaseMaxBytes, countStyle: .binary)
            return AppLocalization.string("What you shared is larger than the \(limit) a knowledge base save can carry.")
        }
        return nil
    }

    /// Tapping it brings Pandora to the front, which picks up the draft:
    /// the notification itself carries nothing but its id.
    private func postReadyNotification(for envelope: ShareDraftEnvelope) async {
        let content = UNMutableNotificationContent()
        if envelope.action.savesToKnowledgeBase {
            content.title = AppLocalization.string("Ready to save to the knowledge base")
            content.body = AppLocalization.string("Tap to open Pandora, which saves it to the folder you picked.")
        } else if envelope.action.sendsOnPickup {
            content.title = AppLocalization.string("Ready to send in Pandora")
            content.body = AppLocalization.string("Tap to open Pandora, which sends it to Pandora.")
        } else {
            content.title = AppLocalization.string("Draft ready in Pandora")
            content.body = AppLocalization.string("Tap to review it before you send it.")
        }
        content.threadIdentifier = "conduit.share-draft"
        let request = UNNotificationRequest(
            identifier: ShareDraftInbox.notificationIdentifierPrefix + envelope.id.uuidString,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension ShareDraftProblem {
    /// What the share sheet says about it. A file over the share's own
    /// maximum may still fit the composer's higher limit; one over the
    /// composer's limit needs that limit raised.
    func message(composerLimitMegabytes: Int?) -> String {
        switch self {
        case .fileTooLarge(let name, let limitBytes):
            let limit = ByteCountFormatter.string(fromByteCount: limitBytes, countStyle: .binary)
            let tooLarge = AppLocalization.string("\(name) is larger than the \(limit) a shared file can be.")
            let composerTakesMore = (composerLimitMegabytes ?? ShareDraftLimits.defaultFileMegabytes) > ShareDraftLimits.maximumFileMegabytes
            return tooLarge + " " + (composerTakesMore
                ? AppLocalization.string("Attach it from Pandora instead.")
                : AppLocalization.string("You can raise the limit in Pandora's Settings › Chat."))
        case .totalTooLarge(let name, let limitBytes):
            let limit = ByteCountFormatter.string(fromByteCount: limitBytes, countStyle: .binary)
            return AppLocalization.string("\(name) was left out: one share can carry \(limit) in all.")
        case .tooManyFiles(let droppedCount, let limitCount):
            return AppLocalization.string("\(droppedCount) more files were left out.") + " "
                + AppLocalization.string("One share can carry \(limitCount) files.")
        case .textTruncated(let limitCount):
            return AppLocalization.string("The text was cut to its first \(limitCount) characters.")
        case .unreadable(let name, let reason):
            // The system's own words, already in the phone's language, so
            // one try on a device shows which step failed (issue 1747).
            let line = AppLocalization.string("\(name) couldn't be read.")
            guard let reason, !reason.isEmpty else { return line }
            return line + "\n" + reason
        }
    }
}
