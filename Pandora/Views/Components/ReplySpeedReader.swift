//
//  ReplySpeedReader.swift
//  Pandora
//
//  Reads the open chat's reply speeds (ReplySpeeds) while Settings > Chat >
//  Show reply speed or Show provider is on: as the chat opens and as each
//  turn ends. Draws
//  nothing; the reply rows show what it read.
//

import SwiftUI

struct ReplySpeedReader: View {
    let appState: AppState
    /// The open chat: another starts with none.
    let openChatID: String?
    /// A reply runs: its speed is read once its turn ends.
    let isBusy: Bool
    /// The chat shows (the app is active, the tab and the chat on screen).
    let isShowing: Bool

    @AppStorage(ReplySpeeds.preferenceKey) private var speedShown = false
    @AppStorage(ReplySpeeds.providerPreferenceKey) private var providerShown = false

    private var enabled: Bool { speedShown || providerShown }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: "\(openChatID ?? "")|\(isBusy)|\(isShowing)|\(speedShown)|\(providerShown)") {
                guard enabled else {
                    if appState.openChatReplySpeeds != nil { appState.openChatReplySpeeds = nil }
                    return
                }
                // A switch just turned off hides its part now, even if the read below fails.
                if var kept = appState.openChatReplySpeeds {
                    kept.keepOnly(speeds: speedShown, providers: providerShown)
                    if kept != appState.openChatReplySpeeds { appState.openChatReplySpeeds = kept }
                }
                guard let asked = openChatID, isShowing else { return }
                // A turn still running: read as its calls land, so the bar under the
                // composer climbs with them. The reply on screen is still being
                // written, so no speed goes to its row.
                repeat {
                    if isBusy { dropUnsaved() }
                    let read = await appState.loadOpenChatReplySpeeds()
                    guard !Task.isCancelled, openChatID == asked, enabled else { return }
                    if var answer = read {
                        answer.chatID = asked
                        // Only what a switch shows: the rows draw whatever is kept.
                        answer.keepOnly(speeds: speedShown, providers: providerShown)
                        answer.lendNewestToStreamedReply(rowsOnScreen: appState.chatRowsOnScreen)
                        if appState.openChatReplySpeeds != answer { appState.openChatReplySpeeds = answer }
                    } else if !isBusy {
                        // A failed read keeps the saved rows' speeds, never an earlier turn's on the newest reply.
                        dropUnsaved()
                    }
                    guard isBusy else { return }
                    try? await Task.sleep(for: .seconds(3))
                } while !Task.isCancelled && openChatID == asked && isShowing && enabled
            }
    }

    private func dropUnsaved() {
        guard let speeds = appState.openChatReplySpeeds, speeds.hasUnsaved || speeds.newestRow != nil else { return }
        appState.openChatReplySpeeds?.dropUnsaved()
    }
}
