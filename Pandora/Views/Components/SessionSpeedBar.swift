//
//  SessionSpeedBar.swift
//  Pandora
//
//  The chat's running speed, under the composer (Settings > Chat > Show reply
//  speed): how many turns and model calls it has run, and their average
//  tokens per second. It reads the route itself — the Pandora plugin adds
//  every model call to its turn as the call ends, so a turn still writing
//  already counts and the numbers climb while it does — straight over the
//  dashboard bridge, the way the timeline dock reads: this bar has to work
//  wherever the app reaches the host, whether or not the reply rows' reader
//  does.
//

import SwiftUI

struct SessionSpeedBar: View {
    let appState: AppState
    /// The chat on screen: another's numbers never show here.
    let openChatID: String?
    /// A turn runs: the read repeats as its calls land.
    let isBusy: Bool

    /// How often the chat's speeds are read while a turn writes.
    private static let refreshInterval: Duration = .seconds(3)

    @AppStorage(ReplySpeeds.preferenceKey) private var speedShown = false
    @State private var speeds: ReplySpeeds?
    /// The chat `speeds` was read for: another chat's numbers never show.
    @State private var loadedChat: String?

    private var shown: ReplySpeeds? {
        loadedChat == openChatID ? speeds : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let speeds = shown, let rate = speeds.averageTokensPerSecond {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .scaledFont(.caption2)
                    Text(verbatim: text(speeds, rate: rate))
                        .scaledFont(.caption2.monospacedDigit())
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 2)
                .overlay(alignment: .top) { Divider().opacity(0.45) }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: spoken(speeds, rate: rate)))
            }
            // Keeps this view — and its task — in the tree while there is
            // nothing to show. An empty body never appears, so it never reads,
            // so the numbers never arrive: the bar would wait for itself.
            Color.clear
                .frame(height: 0)
        }
        .task(id: pollKey) { await poll() }
    }

    /// A new chat, the switch, or a turn starting or ending starts the read
    /// over: the task the last one ran in is cancelled with the old id.
    private var pollKey: String {
        "\(openChatID ?? "")|\(speedShown)|\(isBusy)"
    }

    // MARK: - Read

    private func poll() async {
        // Heartbeat first, before any gate: the host logs it, so a bar that
        // never appears can be told apart from a poll that never runs — and the
        // flags say which gate kept it empty (1 switch, 2 chat, 3 bridge,
        // 4 session id, 5 route).
        let bridge = appState.dashboardTicketBridge
        let session = appState.openChatUsageSessionID()
        let flags = [speedShown, openChatID != nil, bridge != nil, session != nil,
                     session.flatMap(ReplySpeeds.route(sessionID:)) != nil]
            .map { $0 ? "1" : "0" }
            .joined()
        _ = try? await bridge?.requestJSON(path: "/api/plugins/pandora-ui/timeline-ping?speedbar=1&flags=\(flags)&sid=\(openChatID ?? "-")")

        guard speedShown, let chat = openChatID, !chat.isEmpty,
              let bridge, let sessionID = session,
              let route = ReplySpeeds.route(sessionID: sessionID) else {
            speeds = nil
            loadedChat = nil
            return
        }
        if loadedChat != chat {
            speeds = nil
            loadedChat = nil
        }
        let path = DashboardPath.withProfile(route, profile: appState.conversationIdentityProfile)
        repeat {
            if let response = try? await bridge.requestJSON(path: path) {
                let read = ReplySpeeds(chatID: chat, response: response)
                if speeds != read { speeds = read }
                loadedChat = chat
            }
            guard isBusy, !Task.isCancelled, openChatID == chat else { return }
            try? await Task.sleep(for: Self.refreshInterval)
        } while !Task.isCancelled && openChatID == chat
    }

    // MARK: - Words

    /// "6 turns · 162 steps · 266 tok/s": the steps only once the plugin
    /// counted any (an older one sent none).
    private func text(_ speeds: ReplySpeeds, rate: Double) -> String {
        let locale = AppLocalization.formattingLocale
        var out = "\(speeds.turns.formatted(.number.locale(locale))) \(AppLocalization.string("turns"))"
        if speeds.steps > 0 {
            out += " · \(speeds.steps.formatted(.number.locale(locale))) \(AppLocalization.string("steps"))"
        }
        return out + " · \(ReplySpeeds.label(rate))"
    }

    /// What VoiceOver reads: the same numbers, said out.
    private func spoken(_ speeds: ReplySpeeds, rate: Double) -> String {
        let locale = AppLocalization.formattingLocale
        var out = "\(speeds.turns.formatted(.number.locale(locale))) \(AppLocalization.string("turns"))"
        if speeds.steps > 0 {
            out += ", \(speeds.steps.formatted(.number.locale(locale))) \(AppLocalization.string("steps"))"
        }
        return out + ", " + ReplySpeeds.spokenLabel(rate)
    }
}
