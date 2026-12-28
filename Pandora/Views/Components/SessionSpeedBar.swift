//
//  SessionSpeedBar.swift
//  Pandora
//
//  The chat's running speed, under the composer (Settings > Chat > Show reply
//  speed): how many turns and model calls it has run, and their average
//  tokens per second. It draws what the gateway pushed (`session.stats`,
//  once per settled turn), so it asks for nothing and shows the numbers the
//  moment the host sends them.
//

import SwiftUI

struct SessionSpeedBar: View {
    let appState: AppState
    /// The chat on screen: another's numbers never show here.
    let openChatID: String?

    @AppStorage(ReplySpeeds.preferenceKey) private var speedShown = false

    /// What the bar shows, or nil: the switch off, another chat's numbers, or
    /// nothing counted yet (a chat that has only run prompts with no output).
    private var shown: ReplyStats? {
        guard speedShown, let stats = appState.openChatReplyStats,
              stats.sessionId == openChatID, stats.tokensPerSecond != nil else { return nil }
        return stats
    }

    var body: some View {
        VStack(spacing: 0) {
            if let stats = shown, let rate = stats.tokensPerSecond {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .scaledFont(.caption2)
                    Text(verbatim: text(stats, rate: rate))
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
                .accessibilityLabel(Text(verbatim: spoken(stats, rate: rate)))
            }
            // Keeps this view in the tree while there is nothing to show.
            Color.clear
                .frame(height: 0)
        }
    }

    /// "6 turns · 162 steps · 266 tok/s": the steps only once the host
    /// counted any.
    private func text(_ stats: ReplyStats, rate: Double) -> String {
        let locale = AppLocalization.formattingLocale
        var out = "\(stats.turns.formatted(.number.locale(locale))) \(AppLocalization.string("turns"))"
        if stats.steps > 0 {
            out += " · \(stats.steps.formatted(.number.locale(locale))) \(AppLocalization.string("steps"))"
        }
        return out + " · \(ReplySpeeds.label(rate))"
    }

    /// What VoiceOver reads: the same numbers, said out.
    private func spoken(_ stats: ReplyStats, rate: Double) -> String {
        let locale = AppLocalization.formattingLocale
        var out = "\(stats.turns.formatted(.number.locale(locale))) \(AppLocalization.string("turns"))"
        if stats.steps > 0 {
            out += ", \(stats.steps.formatted(.number.locale(locale))) \(AppLocalization.string("steps"))"
        }
        return out + ", " + ReplySpeeds.spokenLabel(rate)
    }
}
