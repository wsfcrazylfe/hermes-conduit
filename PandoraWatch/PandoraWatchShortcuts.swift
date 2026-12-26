//
//  PandoraWatchShortcuts.swift
//  Pandora Watch
//
//  Talk to Hermes in Siri and the Shortcuts app, so the Action button's
//  Shortcut option can start a call on watchOS before 26 too.
//

import AppIntents

struct PandoraWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToHermesIntent(),
            phrases: [
                "Talk to Pandora in \(.applicationName)",
                "Start a \(.applicationName) call",
            ],
            shortTitle: "Talk to Pandora",
            systemImageName: "waveform"
        )
    }
}
