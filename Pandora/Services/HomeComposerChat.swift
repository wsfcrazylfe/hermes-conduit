import Combine
import Foundation

/// Bots Home's lone-bot field as the chat composer: the same bar as a
/// chat's (attachments, the knowledge base, pictures, dictation, voice),
/// writing to the bot's Bot Chat. A message opens that chat from Bots Home
/// first, as the plain Ask field did (`AppState.askBotFromHome`), then
/// sends there through the chat's own composer path. Everything else the
/// composer asks of a chat is AppState's, as it is for the chat on screen.
@MainActor
final class HomeComposerChat: ComposerChat {
    let appState: AppState
    let bot: BotProfile
    /// Whether the Bot Chat opens with the zoom (from Bots Home, not beside).
    let zooms: Bool

    init(bot: BotProfile, appState: AppState, zooms: Bool) {
        self.bot = bot
        self.appState = appState
        self.zooms = zooms
    }

    /// Its Return key sends: no chat is pushed behind Bots Home.
    var composerOwnsKeyboard: Bool { true }

    // MARK: Which chat, and its draft

    var composerChanges: AnyPublisher<Void, Never>? { nil }
    var activeProfile: String { bot.name }
    var activeSessionId: String? { appState.activeSessionId }
    var activeDashboardID: UUID? { appState.activeDashboardID }
    var activeChatScrollSessionIdentity: ChatScrollSessionIdentity { appState.activeChatScrollSessionIdentity }
    var displayedChatTitle: String { bot.displayLabel }

    /// The home field's own draft: per bot, apart from any chat's.
    private var homeDraftKey: ComposerDraftKey {
        ComposerDraftKey(
            dashboard: appState.activeDashboardID,
            profile: bot.name,
            sessionID: "bot-home-\(bot.name)"
        )
    }

    var composerDraftKeyOnScreen: ComposerDraftKey { homeDraftKey }
    var durableComposerDraftKeyOnScreen: ComposerDraftKey { homeDraftKey }

    func composerDraftKeysAreSameChat(_ lhs: ComposerDraftKey, _ rhs: ComposerDraftKey) -> Bool {
        lhs == rhs || appState.composerDraftKeysAreSameChat(lhs, rhs)
    }

    func composerDraftOwner(for key: ComposerDraftKey) -> String? {
        appState.composerDraftOwner(for: key)
    }

    func composerDraftKey(_ key: ComposerDraftKey, isNotChatOf owner: String) -> Bool {
        appState.composerDraftKey(key, isNotChatOf: owner)
    }

    // MARK: Its turn and whether the field takes a message

    private var connected: Bool { appState.isConnected }

    var turnState: TurnState { connected ? .idle : .reconnecting }
    var isBusy: Bool { false }
    var chatIsConnected: Bool { connected }
    var chatRuntimeState: RuntimeState { appState.chatRuntimeState }
    var isCompressingActiveSession: Bool { false }
    var composerIsEnabled: Bool { connected }
    var composerWaitsForChat: Bool { false }
    var composerWaitsForResync: Bool { false }
    var composerTakesText: Bool { composerIsEnabled }
    var composerSendIsChecking: Bool { false }

    func composerAction(hasText: Bool, hasAttachments: Bool) -> ComposerAction {
        guard composerIsEnabled else { return .unavailable }
        return hasText || hasAttachments ? .send : .unavailable
    }

    var composerPlaceholder: String { AppLocalization.string("Message \(bot.displayLabel)…") }
    var composerShortPlaceholder: String { composerPlaceholder }
    var composerNotice: String? { appState.composerNotice }
    var composerNoticeSystemImage: String { appState.composerNoticeSystemImage }
    func dismissComposerNotice() { appState.dismissComposerNotice() }

    // MARK: Sending and stopping

    func composerSubmissionContext() -> ComposerSubmissionContext {
        appState.composerSubmissionContext()
    }

    func composerSubmissionStoppedQuietly(_ context: ComposerSubmissionContext) -> Bool {
        appState.composerSubmissionStoppedQuietly(context)
    }

    func submitComposer(
        text: String,
        attachments: [Attachment],
        context: ComposerSubmissionContext?,
        onBusy: (() -> Void)?,
        busyMode: BusyInputMode?,
        runsSlashCommands: Bool,
        voiceTurn: Bool,
        turnSurface: TurnSurface?
    ) async -> Bool {
        // Open the bot's Bot Chat from Bots Home first, then send there as
        // the chat's own composer does (a running turn gets Steer or Queue).
        let opened = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            appState.openBotChatFromHome(bot, zooms: zooms) { ok in
                continuation.resume(returning: ok)
            }
        }
        guard opened, appState.activeBotChatProfile == bot.name else { return false }
        return await appState.submitComposer(
            text: text,
            attachments: attachments,
            onBusy: onBusy,
            busyMode: busyMode,
            runsSlashCommands: runsSlashCommands,
            voiceTurn: voiceTurn,
            turnSurface: turnSurface
        )
    }

    @discardableResult
    func sendWhenConnected(_ text: String, replyReference: ComposerReplyReference?) -> Bool {
        false
    }

    @discardableResult
    func cancelCurrent(stopsWorkstream: Bool) async -> Bool {
        await appState.cancelCurrent(stopsWorkstream: stopsWorkstream)
    }

    func returnFailedComposerSubmission(
        _ draft: ComposerDraft,
        key: ComposerDraftKey,
        dashboardID: UUID,
        title: String,
        stoppedQuietly: Bool
    ) {
        appState.returnFailedComposerSubmission(
            draft, key: key, dashboardID: dashboardID, title: title, stoppedQuietly: stoppedQuietly
        )
    }

    // MARK: What the field suggests and shows

    var slashCommands: [SlashCommand] { appState.slashCommands }
    var slashSubcommands: [String: [String]] { appState.slashSubcommands }
    var composerMentionCandidates: [MentionAutocomplete.Candidate] { appState.composerMentionCandidates }
    var planAlertOnScreen: PlanAlertShown? { appState.planAlertOnScreen }
    var reasoningLevelsOnScreen: [ReasoningEffortLevel] { appState.reasoningLevelsOnScreen }
    func refreshContextUsage() async -> ContextBreakdown? { await appState.refreshContextUsage() }
    func noteComposerUserEdit() { appState.noteComposerUserEdit() }
    var predictive: PredictiveStore { appState.predictive }
    func predictiveDraftChanged(_ text: String) { appState.predictiveDraftChanged(text) }

    // MARK: Dictation

    func makeDictationGateway() -> HermesVoiceGateway? { appState.makeDictationGateway() }
    var dictationClipsOnTheirWay: Set<UUID> { appState.dictationClipsOnTheirWay }
    func restoreRetriedDictation(_ words: String, clipID: UUID, dashboardID: UUID, key: ComposerDraftKey) {
        appState.restoreRetriedDictation(words, clipID: clipID, dashboardID: dashboardID, key: key)
    }

    // MARK: Requests for the composer

    var composerPrefillToken: UUID { appState.composerPrefillToken }
    var composerPrefillText: String { appState.composerPrefillText }
    var composerPrefillDraftKey: ComposerDraftKey? { appState.composerPrefillDraftKey }
    func consumeComposerPrefill(_ token: UUID) { appState.consumeComposerPrefill(token) }
    var composerQuoteRequest: ComposerQuoteRequest? { appState.composerQuoteRequest }
    func consumeComposerQuoteRequest(_ id: UUID) { appState.consumeComposerQuoteRequest(id) }
    var composerDropRequest: AttachmentDropRequest? { appState.composerDropRequest }
    func consumeComposerDropRequest(_ id: UUID) -> Bool { appState.consumeComposerDropRequest(id) }
    var composerFocusRequest: ComposerFocusRequest? { appState.composerFocusRequest }
    func consumeComposerFocusRequest(_ id: UUID) { appState.consumeComposerFocusRequest(id) }
    var composerRestoreRequests: [ComposerRestoreRequest] { appState.composerRestoreRequests }
    func consumeComposerRestoreRequest(_ id: UUID) { appState.consumeComposerRestoreRequest(id) }
    var predictiveComposerRequest: PredictiveComposerRequest? { appState.predictiveComposerRequest }
    func consumePredictiveComposerRequest(_ id: UUID) { appState.consumePredictiveComposerRequest(id) }
}
