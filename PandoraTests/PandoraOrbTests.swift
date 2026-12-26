import XCTest
@testable import Pandora

/// The orbs that show what a bot is doing (docs/design/animation-libraries.md,
/// Eric 2026-11-29), drawn from thinking-orbs' SwiftUI port.
final class PandoraOrbTests: XCTestCase {
    func testTheOrbFollowsTheKindOfStep() {
        XCTAssertEqual(PandoraOrb.state(forTool: "web_search"), .searching)
        XCTAssertEqual(PandoraOrb.state(forTool: "read_file"), .searching)
        XCTAssertEqual(PandoraOrb.state(forTool: "terminal"), .solving)
        XCTAssertEqual(PandoraOrb.state(forTool: "execute_code"), .solving)
        XCTAssertEqual(PandoraOrb.state(forTool: "delegate_task"), .connecting)
        XCTAssertEqual(PandoraOrb.state(forTool: "mcp_github_create_issue"), .connecting)
        XCTAssertEqual(PandoraOrb.state(forTool: "todo"), .working)
        XCTAssertEqual(PandoraOrb.state(forTool: nil), .working)

        XCTAssertEqual(PandoraOrb.state(for: BotLiveStep(phase: .thinking, tool: nil, since: 0)), .composing)
        XCTAssertEqual(PandoraOrb.state(for: BotLiveStep(phase: .tool, tool: .terminal, since: 0)), .solving)
        XCTAssertEqual(PandoraOrb.state(for: BotLiveStep(phase: .tool, tool: .web, since: 0)), .searching)
        XCTAssertEqual(PandoraOrb.state(for: BotLiveStep(phase: .tool, tool: .messages, since: 0)), .connecting)
        XCTAssertEqual(PandoraOrb.state(for: BotLiveStep(phase: .approval, tool: nil, since: 0)), .working)
        XCTAssertEqual(PandoraOrb.state(for: nil), .working)
    }

    func testABotAtWorkShowsAnOrbInItsPill() {
        XCTAssertEqual(BotPortraitStatus.working(2).orb, .working)
        XCTAssertEqual(BotPortraitStatus.replying(nil).orb, .composing)
        XCTAssertEqual(BotPortraitStatus.replying(BotLiveStep(phase: .tool, tool: .web, since: 0)).orb, .searching)
        XCTAssertEqual(BotPortraitStatus.replying(nil).tint, .blue, "the working blue, not the buttons' gold")
        XCTAssertNil(BotPortraitStatus.needsYou(1).orb)
        XCTAssertNil(BotPortraitStatus.idle.orb)
    }

    // Issue 4584: a row-sized orb draws at 30 frames a second; a larger
    // one keeps the display's rate.
    func testASmallOrbDrawsAtThirtyFramesASecond() {
        XCTAssertEqual(ThinkingOrb.frameInterval(side: 20) ?? 0, 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(ThinkingOrb.frameInterval(side: 48) ?? 0, 1.0 / 30, accuracy: 1e-9)
        XCTAssertNil(ThinkingOrb.frameInterval(side: 49))
        XCTAssertNil(ThinkingOrb.frameInterval(side: 120))
    }

    func testEveryStateDrawsDotsAtBothSizes() {
        for state in OrbState.allCases {
            for size in OrbSize.allCases {
                let frame = orbFrame(state: state, size: size, t: 0.6)
                XCTAssertFalse(frame.dots.isEmpty, "\(state) at \(size)")
                for dot in frame.dots {
                    XCTAssertTrue(dot.x.isFinite && dot.y.isFinite && dot.r > 0, "\(state) at \(size)")
                }
            }
        }
    }

    func testAStepWaitingOnThePersonShowsTheAppsWait() {
        XCTAssertTrue(PandoraOrb.waitsOnPerson(BotLiveStep(phase: .approval, tool: nil, since: 0)))
        XCTAssertTrue(PandoraOrb.waitsOnPerson(BotLiveStep(phase: .input, tool: nil, since: 0)))
        XCTAssertFalse(PandoraOrb.waitsOnPerson(BotLiveStep(phase: .tool, tool: .web, since: 0)))
        XCTAssertFalse(PandoraOrb.waitsOnPerson(nil))
    }

    func testTheOrbHoldsStillInLowPowerModeAndWhenHot() {
        XCTAssertTrue(PandoraOrb.moves(lowPowerMode: false, thermalState: .nominal))
        XCTAssertTrue(PandoraOrb.moves(lowPowerMode: false, thermalState: .fair))
        XCTAssertFalse(PandoraOrb.moves(lowPowerMode: true, thermalState: .nominal))
        XCTAssertFalse(PandoraOrb.moves(lowPowerMode: false, thermalState: .serious))
    }

    func testARunningChatIsTheWorkingBlue() {
        XCTAssertEqual(V2SessionStatus.running.color, .blue)
        XCTAssertNil(BotPortraitStatus.working(1).symbol, "the pill draws the orb")
        XCTAssertNil(BotPortraitStatus.replying(nil).symbol)
        let asking = BotPortraitStatus.replying(BotLiveStep(phase: .approval, tool: nil, since: 0))
        XCTAssertNil(asking.orb, "a reply waiting on the person isn't a bot at work")
        XCTAssertNotNil(asking.symbol)
    }

    func testTheTintIsTheSystemBlue() {
        XCTAssertEqual(PandoraOrb.workingBlue(.light), OrbTint(r: 0, g: 122, b: 255))
        XCTAssertEqual(PandoraOrb.workingBlue(.dark), OrbTint(r: 10, g: 132, b: 255))
    }

    func testRunningWorkDrawsTheWorkingOrb() throws {
        func item(_ status: String, ask: String = "") throws -> BotWorkItem {
            try XCTUnwrap(BotWorkItem(row: ["ref": "W1", "kind": "workstream", "status": status, "screen_ask": ask]))
        }
        XCTAssertTrue(BotWorkLook.drawsOrb(try item("running")))
        XCTAssertTrue(BotWorkLook.drawsOrb(try item("starting")))
        for status in ["waiting", "needs_you", "interrupted", "failed", "ready", "done", "stopped"] {
            XCTAssertFalse(BotWorkLook.drawsOrb(try item(status)), status)
        }
        XCTAssertFalse(BotWorkLook.drawsOrb(try item("running", ask: "Sign in")), "waiting on the screen is the app waiting on you")
        let resolved = try XCTUnwrap(BotWorkItem(row: ["ref": "W2", "kind": "workstream", "status": "running", "closed": true]))
        XCTAssertFalse(BotWorkLook.drawsOrb(resolved), "resolved mid-run keeps its archive mark")
        let ask = try XCTUnwrap(BotWorkItem(row: ["ref": "A1", "kind": "ask_in", "status": "running"]))
        XCTAssertTrue(BotWorkLook.drawsOrb(ask), "another bot working on an ask is a bot at work too")
    }
}
