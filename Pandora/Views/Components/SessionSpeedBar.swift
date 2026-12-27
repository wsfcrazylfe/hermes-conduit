//
//  SessionSpeedBar.swift
//  Pandora
//
//  The chat's running speed, under the composer (Settings > Chat > Show reply
//  speed): how many turns and model calls it has run, and their average
//  tokens per second. It draws what ReplySpeedReader already read
//  (ReplySpeeds): the Pandora plugin adds every model call to its turn as
//  the call ends, so a turn still writing already counts and the numbers
//  climb while it does.
//

import SwiftUI

struct SessionSpeedBar: View {
    let appState: AppState
    /// The chat on screen: another's numbers never show here.
    let openChatID: String?

    @AppStorage(ReplySpeeds.preferenceKey) private var speedShown = false

    /// What the bar shows, or nil: the switch off, another chat's numbers, or
    /// nothing timed yet (a chat that has only run prompts with no output).
    private var shown: ReplySpeeds? {
        guard speedShown, let speeds = appState.replySpeedsOnScreen,
              speeds.chatID == openChatID, speeds.averageTokensPerSecond != nil else { return nil }
        return speeds
    }

    var body: some View {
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
    }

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
