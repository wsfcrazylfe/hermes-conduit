//
//  AppState+ShareDraft.swift
//  Pandora
//
//  Drafts shared from other apps (#812). The share extension leaves each one
//  in the App Group's ShareInbox (Shared/ShareDraft) with the dashboard,
//  profile and chat it is for. When Pandora comes to the front it takes the
//  oldest, opens that chat the way a widget does (WidgetLaunchCoordinator),
//  and puts the text and files in the chat's composer, like words a waiting
//  message gives back. Nothing is sent: the user reviews it and sends it.
//  A share marked Sort it out or Remember it is the exception: it opens a
//  new chat and is sent there with its instruction; one that can't be sent
//  lands in the composer instead.
//
//  A draft with no dashboard of its own (shared before Pandora listed any
//  chats) goes to the only dashboard, or the user picks one.
//

import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// A shared draft whose chat is opening.
struct SharedDraftLaunch: Equatable {
    let envelopeID: UUID
    let link: WidgetLaunchLink
}

/// A shared draft waiting for the user to say which dashboard it's for.
struct SharedDraftChoice: Identifiable, Equatable {
    let id: UUID
    let dashboards: [SavedDashboard]
}

/// What became of a shared draft's files on their way into the composer.
struct SharedDraftStagedFiles: Equatable {
    var attachments: [Attachment] = []
    var oversized: [String] = []
    var failed: [String] = []
}

/// What became of a draft saved into the knowledge base.
enum SharedDraftKnowledgeBaseOutcome: Equatable {
    case saved(note: String, folder: String)
    case failed(String)
}

extension AppState {
    var shareDraftInbox: ShareDraftInbox? {
        shareDraftInboxOverride ?? ShareDraftInbox.production
    }

    /// The composer's attachment limit, for the share sheet to cap files
    /// the same way.
    func publishShareDraftSettings() {
        let stored = UserDefaults.standard.integer(forKey: AttachmentSizeLimit.preferenceKey)
        ShareDraftSettings.publishComposerLimit(
            megabytes: AttachmentSizeLimit.clampedMegabytes(stored),
            to: shareDraftSettingsDefaultsOverride ?? ShareDraftSettings.groupDefaults
        )
    }

    /// Publishes the knowledge base's folders to the share sheet, so a
    /// shared document can be saved into one (POST /kb/upload). A failed
    /// read keeps what was published before; a host that reports no
    /// kb-upload route publishes none.
    func refreshShareDraftKnowledgeBase() async {
        let defaults = shareDraftSettingsDefaultsOverride ?? ShareDraftSettings.groupDefaults
        guard notifierPlugin.mayServe(KnowledgeBaseClient.uploadCapability) else {
            ShareDraftSettings.publishKnowledgeBase(enabled: false, folders: [], to: defaults)
            return
        }
        guard let bridge = dashboardTicketBridge else { return }
        do {
            let answer = try await KnowledgeBaseClient.folders(from: bridge)
            ShareDraftSettings.publishKnowledgeBase(
                enabled: true, folders: answer.folders,
                maxMegabytes: answer.maxFileMegabytes, to: defaults
            )
        } catch DashboardTicketBridgeError.http(let status, _) where status == 404 || status == 405 {
            ShareDraftSettings.publishKnowledgeBase(enabled: false, folders: [], to: defaults)
        } catch {
            // Offline or still connecting: the folders published before stay.
        }
    }

    // MARK: Picking up

    /// Takes the oldest shared draft, if Pandora isn't busy with one, and
    /// opens its chat. On the sign-in screen or in a call, drafts wait
    /// (until they expire); a draft already handed to the composer, or one
    /// the user put off, is skipped.
    func pickUpSharedDrafts(now: Date = Date()) {
        guard sharedDraftLaunch == nil, !isDeliveringSharedDraft, sharedDraftChoice == nil,
              isSceneActive, !showLogin, !isVoiceCallInProgress,
              let inbox = shareDraftInbox,
              !savedDashboardRegistry.dashboards.isEmpty else { return }
        let inComposer = Set(composerRestoreRequests.compactMap(\.sharedDraftID))
        setAsideSharedDraftThatStoppedPandora(in: inbox)
        guard let next = inbox.pending(now: now).first(where: {
            !inComposer.contains($0.envelope.id) && !postponedSharedDraftIDs.contains($0.envelope.id)
        }) else { return }
        let envelope = next.envelope
        if envelope.action.savesToKnowledgeBase {
            // Saved into the knowledge base, not a chat: nothing to open.
            if startSharedDraftKnowledgeBaseDelivery(envelope) { return }
            postponedSharedDraftIDs.insert(envelope.id)
            pickUpSharedDrafts()
            return
        }
        if let workspace = envelope.workspace, savedDashboardRegistry.dashboard(with: workspace.dashboardID) != nil {
            launchSharedDraft(envelope, workspace: workspace)
            return
        }
        // Shared without a dashboard, or for one since removed: its chat
        // can't be found, so it starts a new one where the user says.
        let dashboards = savedDashboardRegistry.dashboards
        if dashboards.count == 1, let only = dashboards.first {
            launchSharedDraft(envelope, workspace: sharedDraftWorkspace(on: only.id), startsNewChat: true)
        } else {
            sharedDraftChoice = SharedDraftChoice(id: envelope.id, dashboards: dashboards)
        }
    }

    /// The Darwin notification the extension posts: a Pandora already on
    /// screen takes the draft now.
    func sharedDraftWasStaged() {
        guard isSceneActive else { return }
        pickUpSharedDrafts()
    }

    /// The user picked the dashboard for a draft that didn't say. The
    /// dialog may already have cleared the choice as it closed.
    func chooseDashboardForSharedDraft(_ dashboardID: UUID, for choice: SharedDraftChoice) {
        if sharedDraftChoice?.id == choice.id { sharedDraftChoice = nil }
        guard sharedDraftLaunch == nil, !isDeliveringSharedDraft else { return }
        guard choice.dashboards.contains(where: { $0.id == dashboardID }),
              savedDashboardRegistry.dashboard(with: dashboardID) != nil,
              let draft = shareDraftInbox?.pending(id: choice.id) else { return }
        launchSharedDraft(draft.envelope, workspace: sharedDraftWorkspace(on: dashboardID), startsNewChat: true)
    }

    /// The user threw the draft away instead. The next one is offered once
    /// the dialog has gone.
    func discardSharedDraft(_ choice: SharedDraftChoice) {
        if sharedDraftChoice?.id == choice.id { sharedDraftChoice = nil }
        removeSharedDraft(choice.id)
        Task { @MainActor [weak self] in self?.pickUpSharedDrafts() }
    }

    /// Dismissed without a choice: asked again next time Pandora comes to
    /// the front, and drafts behind it go ahead meanwhile.
    func postponeSharedDraftChoice(_ choice: SharedDraftChoice) {
        guard sharedDraftChoice?.id == choice.id else { return }
        sharedDraftChoice = nil
        postponedSharedDraftIDs.insert(choice.id)
        Task { @MainActor [weak self] in self?.pickUpSharedDrafts() }
    }

    /// Sign-out: drafts shared for that dashboard go with it, and a pending
    /// question about drafts is dropped (its list of dashboards is stale).
    func discardSharedDrafts(forDashboard dashboardID: UUID) {
        sharedDraftChoice = nil
        shareDraftInbox?.removeAll { $0.workspace?.dashboardID == dashboardID }
        pruneSharedDraftNotifications()
    }

    private func removeSharedDraft(_ id: UUID) {
        shareDraftInbox?.remove(id: id)
        sharedDraftOpeningEnded(id)
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: [ShareDraftInbox.notificationIdentifierPrefix + id.uuidString]
        )
    }

    /// "Draft ready" notifications whose draft is gone (opened, discarded,
    /// expired or signed out) leave Notification Center.
    func pruneSharedDraftNotifications() {
        guard let inbox = shareDraftInbox else { return }
        let waiting = Set(inbox.pending().map { ShareDraftInbox.notificationIdentifierPrefix + $0.envelope.id.uuidString })
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let delivered = await center.deliveredNotifications().map(\.request.identifier)
            let stale = delivered.filter { $0.hasPrefix(ShareDraftInbox.notificationIdentifierPrefix) && !waiting.contains($0) }
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        }
    }

    /// The profile a draft opens in on a dashboard it didn't name: the one
    /// in use there, or the one last used.
    private func sharedDraftWorkspace(on dashboardID: UUID) -> WidgetWorkspaceID {
        if dashboardID == activeDashboardID { return WidgetWorkspaceID(dashboardID: dashboardID, profile: activeProfile) }
        let remembered = widgetStore?.read()?.workspaces.first { $0.id.dashboardID == dashboardID }?.id.profile
        return WidgetWorkspaceID(dashboardID: dashboardID, profile: remembered ?? "default")
    }

    private func launchSharedDraft(_ envelope: ShareDraftEnvelope, workspace: WidgetWorkspaceID, startsNewChat: Bool = false) {
        let link: WidgetLaunchLink?
        if !startsNewChat, case .conversation(let reference) = envelope.target {
            link = WidgetLaunchLink(action: .resume, workspace: workspace, reference: reference)
        } else {
            link = WidgetLaunchLink(action: .newChat, workspace: workspace, reference: nil)
        }
        guard let link else {
            // A target no launch can name: unusable.
            shareDraftInbox?.remove(id: envelope.id)
            return
        }
        cancelChatResumeRestoration()
        // Marked before the launch starts: if Pandora stops before the
        // draft reaches the composer, the next run sets it aside.
        noteSharedDraftOpening(envelope.id)
        // The same link already on its way (a shortcut's New Chat) goes on
        // as that launch, with its own finish and focus: the draft stays in
        // the inbox for the next pick-up rather than take that finish over
        // (#2867's review, issue 2870).
        guard receiveLaunch(link, origin: .widget) else {
            sharedDraftOpeningEnded(envelope.id)
            return
        }
        // Recorded after receive: a launch for the same link that receive
        // supersedes isn't this one.
        sharedDraftLaunch = SharedDraftLaunch(envelopeID: envelope.id, link: link)
        if showsPendingNewChat { revealChatForWidgetLaunch() }
    }

    // MARK: A draft that stopped Pandora

    /// Where the draft being opened is marked, with the run that opened it,
    /// in the app's own defaults, so the mark outlives a killed process.
    static let sharedDraftOpeningKey = "shareDraft.opening"

    /// Marks the draft as opening in this run, until it reaches the
    /// composer, is sent, or is left in the inbox cleanly.
    func noteSharedDraftOpening(_ id: UUID) {
        defaults.set(["draft": id.uuidString, "run": sharedDraftRunID.uuidString], forKey: Self.sharedDraftOpeningKey)
    }

    /// The draft is no longer opening: the mark goes, if it is this one's.
    func sharedDraftOpeningEnded(_ id: UUID) {
        guard let mark = defaults.dictionary(forKey: Self.sharedDraftOpeningKey) as? [String: String],
              mark["draft"] == id.uuidString else { return }
        defaults.removeObject(forKey: Self.sharedDraftOpeningKey)
    }

    /// Going to the background: whatever this run was opening is left
    /// cleanly (still being copied, or waiting for its composer), so iOS
    /// ending the suspended app doesn't make it look like the cause.
    func endThisRunsSharedDraftOpening() {
        guard let mark = defaults.dictionary(forKey: Self.sharedDraftOpeningKey) as? [String: String],
              mark["run"] == sharedDraftRunID.uuidString else { return }
        defaults.removeObject(forKey: Self.sharedDraftOpeningKey)
    }

    /// A draft an earlier run was opening when it stopped (the app hung and
    /// iOS killed it, or it crashed) isn't opened again: it could stop
    /// Pandora at every launch, which is what issue 4482 did on 2.6.0. It
    /// leaves the inbox and the user is told, so they can share it again.
    /// Nothing is sent and nothing lands in a composer.
    func setAsideSharedDraftThatStoppedPandora(in inbox: ShareDraftInbox) {
        guard let mark = defaults.dictionary(forKey: Self.sharedDraftOpeningKey) as? [String: String] else { return }
        guard mark["run"] != sharedDraftRunID.uuidString else { return }
        defaults.removeObject(forKey: Self.sharedDraftOpeningKey)
        guard let id = mark["draft"].flatMap(UUID.init(uuidString:)), inbox.pending(id: id) != nil else { return }
        removeSharedDraft(id)
        let message = AppLocalization.string("Pandora stopped while opening what you shared from another app, so it let that go. Share it again if you still need it.")
        errorMessage = message
        // The composer shows errorMessage only while it's locked, and the
        // V2 lists cover it, so a notice says it too.
        if V2ShellPreference.isOn { showNotice(message, systemImage: "exclamationmark.circle") }
    }

    // MARK: Saving to the knowledge base

    /// Saves a Save to knowledge base share: its files and text go into the
    /// folder it names through POST /kb/upload, with no chat opened. The
    /// draft leaves the inbox once saved; one that couldn't be saved waits
    /// for the next time Pandora comes to the front. False when there is no
    /// connection to save through yet.
    @discardableResult
    func startSharedDraftKnowledgeBaseDelivery(_ envelope: ShareDraftEnvelope) -> Bool {
        guard !isDeliveringSharedDraft, let inbox = shareDraftInbox,
              let draft = inbox.pending(id: envelope.id) else { return false }
        let override = sharedDraftKnowledgeBaseUploadOverride
        let bridge = dashboardTicketBridge
        guard override != nil || bridge != nil else { return false }
        noteSharedDraftOpening(envelope.id)
        isDeliveringSharedDraft = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome: SharedDraftKnowledgeBaseOutcome
            if let override {
                outcome = await override(draft)
            } else if let bridge {
                outcome = await Self.uploadSharedDraftToKnowledgeBase(draft, from: inbox, using: bridge)
            } else {
                outcome = .failed(AppLocalization.string("Pandora couldn't save it to the knowledge base. It will try again next time you open it."))
            }
            self.isDeliveringSharedDraft = false
            switch outcome {
            case .saved(let note, _):
                self.removeSharedDraft(envelope.id)
                self.showNotice(AppLocalization.string("Saved to the knowledge base: \(note)"), systemImage: "books.vertical.fill")
            case .failed(let message):
                self.sharedDraftOpeningEnded(envelope.id)
                self.postponedSharedDraftIDs.insert(envelope.id)
                self.showNotice(message, systemImage: "exclamationmark.triangle.fill")
            }
            self.pickUpSharedDrafts()
        }
        return true
    }

    /// Handles the draft for a knowledge base save: a single Markdown or text
    /// file becomes the note's text, every other file streams into the
    /// folder's assets folder (POST /kb/upload/asset), then POST /kb/upload
    /// writes the note. A file over what a save takes is refused before
    /// anything is uploaded.
    @MainActor
    static func uploadSharedDraftToKnowledgeBase(
        _ draft: ShareDraftPending,
        from inbox: ShareDraftInbox,
        using bridge: DashboardTicketBridge
    ) async -> SharedDraftKnowledgeBaseOutcome {
        let envelope = draft.envelope
        guard let folder = envelope.knowledgeBaseFolder else {
            return .failed(AppLocalization.string("Pandora couldn't save it to the knowledge base: no folder was picked."))
        }
        let maxBytes = Int64(ShareDraftSettings.knowledgeBaseMaxMegabytes()) * 1024 * 1024
        var text = envelope.text
        var toStream: [(attachment: ShareDraftAttachment, url: URL)] = []
        var inlined = false
        if envelope.attachments.count == 1, let only = envelope.attachments.first {
            let ext = (only.displayName as NSString).pathExtension.lowercased()
            let textExtensions: Set<String> = ["md", "markdown", "txt"]
            if textExtensions.contains(ext), only.byteCount <= Int64(ShareDraftLimits.maximumTextBytes),
               let url = inbox.file(for: only, in: draft),
               let data = try? Data(contentsOf: url), let body = String(data: data, encoding: .utf8) {
                text = body
                inlined = true
            }
        }
        if !inlined {
            for attachment in envelope.attachments {
                guard attachment.byteCount <= maxBytes else {
                    return .failed(AppLocalization.string("What you shared is too large to save in the knowledge base."))
                }
                guard let url = inbox.file(for: attachment, in: draft) else {
                    return .failed(AppLocalization.string("Pandora couldn't read a shared file to save it."))
                }
                toStream.append((attachment, url))
            }
        }
        var assets: [String] = []
        for item in toStream {
            do {
                let asset = try await KnowledgeBaseClient.uploadAsset(
                    folder: folder, name: item.attachment.displayName, file: item.url, from: bridge
                )
                assets.append(asset)
            } catch {
                return .failed(Self.knowledgeBaseSaveFailure(error))
            }
        }
        do {
            let saved = try await KnowledgeBaseClient.upload(
                folder: folder, text: text, assets: assets, from: bridge
            )
            return .saved(note: saved.note, folder: saved.folder)
        } catch {
            return .failed(Self.knowledgeBaseSaveFailure(error))
        }
    }

    /// What a failed knowledge base save says: the server's own refusal when
    /// it names one, else that it will be tried again next time.
    nonisolated static func knowledgeBaseSaveFailure(_ error: Error) -> String {
        if case DashboardTicketBridgeError.http(let status, let detail) = error {
            switch status {
            case 413:
                return AppLocalization.string("What you shared is too large to save in the knowledge base.")
            case 404, 405:
                return AppLocalization.string("This Pandora can't save into the knowledge base. Update the Pandora plugin.")
            default:
                if (400..<500).contains(status), !detail.isEmpty { return detail }
            }
        }
        return AppLocalization.string("Pandora couldn't save it to the knowledge base. It will try again next time you open it.")
    }

    // MARK: Delivering

    /// The coordinator ended a launch. A shared draft's goes in the composer
    /// on screen: its chat's, when the launch opened it; otherwise the
    /// chat the user is in, and they're told why. Superseded by something
    /// newer the user did (a widget, a link, a chat they opened), it stays
    /// in the inbox for the next time Pandora comes to the front, rather
    /// than land in a chat it wasn't for.
    func sharedDraftLaunchEnded(_ link: WidgetLaunchLink, outcome: WidgetLaunchOutcome?) {
        guard let launch = sharedDraftLaunch, launch.link == link else { return }
        sharedDraftLaunch = nil
        guard let outcome else {
            // Superseded: it waits in the inbox, left cleanly.
            sharedDraftOpeningEnded(launch.envelopeID)
            return
        }
        // The finish that follows is this draft's.
        sharedDraftLaunchOwnsFinish = true
        guard let dashboardID = activeDashboardID else {
            sharedDraftOpeningEnded(launch.envelopeID)
            return
        }
        let opened = outcome == .handled
        isDeliveringSharedDraft = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let delivered = await self.deliverSharedDraft(launch.envelopeID, openedItsChat: opened, dashboardID: dashboardID)
            self.isDeliveringSharedDraft = false
            // Delivered, the mark stays until the composer takes it
            // (removeSharedDraft); otherwise it waits, left cleanly.
            if delivered { self.pickUpSharedDrafts() } else { self.sharedDraftOpeningEnded(launch.envelopeID) }
        }
    }

    /// Moves the draft's files into the composer's staging folder (checked
    /// against the composer's limit, pictures normalized as when attached
    /// in Pandora) and hands its text and files to the composer on screen.
    /// The draft leaves the inbox once the composer has it
    /// (`sharedDraftReachedComposer`). Nothing is sent. False when the
    /// dashboard or the chat on screen changed meanwhile: the draft waits.
    @discardableResult
    func deliverSharedDraft(_ id: UUID, openedItsChat: Bool, dashboardID: UUID) async -> Bool {
        guard let inbox = shareDraftInbox, let draft = inbox.pending(id: id) else { return false }
        let stored = UserDefaults.standard.integer(forKey: AttachmentSizeLimit.preferenceKey)
        let limit = AttachmentSizeLimit.clampedMegabytes(stored)
        // The chat the draft lands in, as it is on screen now: the user
        // can move to another one while the files are copied.
        let destinationKey = composerDraftKeyOnScreen
        let staged = await Task.detached(priority: .userInitiated) {
            Self.stageSharedFiles(draft, from: inbox, limitMegabytes: limit)
        }.value
        // Signed out, or on another dashboard, while the files were copied.
        guard activeDashboardID == dashboardID, inbox.pending(id: id) != nil else {
            staged.attachments.forEach(Self.deleteStagedScreenshot)
            return false
        }
        // Moved to another chat (or profile) while the files were copied:
        // the draft waits in the inbox rather than land in a chat it
        // wasn't for.
        guard composerDraftKeysAreSameChat(destinationKey, composerDraftKeyOnScreen) else {
            staged.attachments.forEach(Self.deleteStagedScreenshot)
            return false
        }
        var content = ComposerDraft(text: draft.envelope.text, attachments: staged.attachments)
        guard !content.isEmpty else {
            removeSharedDraft(id)
            reportSharedDraftProblems(staged, limitMegabytes: limit, openedItsChat: true)
            return true
        }
        let action = draft.envelope.action
        var notice = AppLocalization.string("Shared from another app. Review it, then send it.")
        // The key the composer on screen is loaded with: a resumed chat
        // runs under a new runtime id, which its stored id doesn't match.
        // Taken before a send, so a share whose send fails after the user
        // moved on goes back to its own chat, not the one they opened.
        let restoreKey = composerDraftKeyOnScreen
        let restoreTitle = displayedChatTitle
        if action.sendsOnPickup {
            content.text = Self.sharedDraftPrompt(action, text: draft.envelope.text)
            // Sent only into the new chat it opened: a chat that couldn't
            // open leaves it in the composer of the one on screen.
            if openedItsChat {
                let sent: Bool
                if let override = sharedDraftSendOverride {
                    sent = await override(content.text, content.attachments)
                } else {
                    sent = await submitComposer(
                        text: content.text,
                        attachments: content.attachments,
                        onBusy: {},
                        runsSlashCommands: false
                    )
                }
                if sent {
                    removeSharedDraft(id)
                    reportSharedDraftProblems(staged, limitMegabytes: limit, openedItsChat: true)
                    return true
                }
                notice = AppLocalization.string("Pandora couldn't send what you shared, so it's in the composer. Send it when you're ready.", table: .chat)
            }
        }
        composerRestoreRequests.append(ComposerRestoreRequest(
            // A far chat's words name its own dashboard, as its draft does,
            // so its own composer takes them.
            dashboardID: restoreKey.dashboard ?? dashboardID,
            key: restoreKey,
            draft: content,
            focuses: false,
            pending: nil,
            sharedDraftID: id
        ))
        // Its chat's composer says why. On another chat (the user moved on
        // while it was sent), the notice says which chat holds it, as a
        // refused message's does; files left out aren't mentioned there (the
        // map's ruling: a rare overlap not worth carrying them on the request).
        guard activeDashboardID == dashboardID, restoreKey.profile == activeProfile else { return true }
        if composerDraftKeysAreSameChat(restoreKey, composerDraftKeyOnScreen) {
            composerNotice = notice
            reportSharedDraftProblems(staged, limitMegabytes: limit, openedItsChat: openedItsChat)
        } else {
            let named = restoreTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppLocalization.string("New chat") : restoreTitle
            composerNotice = AppLocalization.string("Your message to “\(named)” wasn't sent. It's back in that chat's draft.", table: .chat)
        }
        composerNoticeSystemImage = "square.and.arrow.down"
        return true
    }

    /// What a Sort it out or Remember it share sends: its instruction to
    /// Hermes, then what was shared. Written as the user's own message in
    /// the App Language, since it shows in the chat as theirs.
    nonisolated static func sharedDraftPrompt(_ action: ShareDraftAction, text: String) -> String {
        let instruction: String
        switch action {
        case .chat, .knowledgeBase:
            return text
        case .sortOut:
            instruction = AppLocalization.string("Sort this out for me: add anything with a date or time to my calendar as events, and anything I need to do as reminders. Then tell me in a line or two what you added and what didn't fit.", table: .chat)
        case .remember:
            instruction = AppLocalization.string("Remember this: keep what's worth knowing later in your memory, briefly and not word for word. Then tell me in one line what you kept.", table: .chat)
        }
        let shared = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return shared.isEmpty ? instruction : instruction + "\n\n" + shared
    }

    /// The composer took a shared draft: it leaves the inbox, and its
    /// "Draft ready" notification goes.
    func sharedDraftReachedComposer(_ id: UUID) {
        removeSharedDraft(id)
    }

    private func reportSharedDraftProblems(_ staged: SharedDraftStagedFiles, limitMegabytes: Int, openedItsChat: Bool) {
        var messages: [String] = []
        if !openedItsChat {
            messages.append(AppLocalization.string("Pandora couldn't open the chat you picked, so the shared draft is in this one."))
        }
        if !staged.oversized.isEmpty {
            messages.append(AttachmentSizeLimit.tooLargeMessage(names: staged.oversized, megabytes: limitMegabytes))
        }
        if !staged.failed.isEmpty {
            let list = staged.failed.joined(separator: ", ")
            messages.append(AppLocalization.string("Could not prepare \(list) for upload."))
        }
        guard !messages.isEmpty else { return }
        errorMessage = messages.joined(separator: "\n")
    }

    nonisolated static func stageSharedFiles(
        _ draft: ShareDraftPending,
        from inbox: ShareDraftInbox,
        limitMegabytes: Int
    ) -> SharedDraftStagedFiles {
        var result = SharedDraftStagedFiles()
        for file in draft.envelope.attachments {
            let name = file.displayName
            guard let source = inbox.file(for: file, in: draft) else {
                result.failed.append(name)
                continue
            }
            if let size = AttachmentSizeLimit.fileSize(at: source),
               !AttachmentSizeLimit.allows(byteCount: size, megabytes: limitMegabytes) {
                result.oversized.append(name)
                continue
            }
            let type = file.typeIdentifier.flatMap { UTType($0) }
                ?? UTType(filenameExtension: (name as NSString).pathExtension)
            do {
                let staged = try AttachmentStaging.destination(for: name)
                try FileManager.default.copyItem(at: source, to: staged)
                switch AttachmentStaging.finishStaging(fileAt: staged, name: name, type: type, limitMegabytes: limitMegabytes) {
                case .staged(let attachment): result.attachments.append(attachment)
                case .tooLarge(let tooLarge): result.oversized.append(tooLarge)
                case .failed(let failed): result.failed.append(failed)
                }
            } catch {
                result.failed.append(name)
            }
        }
        return result
    }
}

/// Listens for the share extension's "a draft is in place" Darwin
/// notification while Pandora runs.
enum SharedDraftStagedObserver {
    private final class Token {}
    private static let token = Token()
    @MainActor private static var isObserving = false

    @MainActor static func start() {
        guard !isObserving else { return }
        isObserving = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(token).toOpaque(),
            { _, _, _, _, _ in
                Task { @MainActor in
                    AppStateRuntimeRegistry.shared.appState.sharedDraftWasStaged()
                }
            },
            ShareDraftInbox.stagedNotificationName as CFString,
            nil,
            .deliverImmediately
        )
    }
}
