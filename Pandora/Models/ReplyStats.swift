//
//  ReplyStats.swift
//  Pandora
//
//  The chat's reply-speed counters, pushed once per settled turn as
//  `session.stats`: how many turns and model calls the chat has run, and
//  their average tokens per second. The gateway publishes them, so the bar
//  under the composer renders what arrives instead of asking for it.
//

import Foundation

struct ReplyStats: Equatable {
    /// The chat the numbers belong to.
    let sessionId: String
    let turns: Int
    let steps: Int
    /// Nil while no writing time was recorded (a host whose plugin predates
    /// the counters, or a chat that has only run prompts).
    let tokensPerSecond: Double?

    init?(payload: [String: AnyCodable]?, sessionId: String) {
        guard !sessionId.isEmpty else { return nil }
        let turns = payload?["turns"]?.intValue ?? 0
        let steps = payload?["steps"]?.intValue ?? 0
        // Nothing counted yet: no reading, rather than a bar of zeroes.
        guard turns > 0 || steps > 0 else { return nil }
        self.sessionId = sessionId
        self.turns = turns
        self.steps = steps
        self.tokensPerSecond = payload?["tokens_per_s"]?.doubleValue
    }
}
