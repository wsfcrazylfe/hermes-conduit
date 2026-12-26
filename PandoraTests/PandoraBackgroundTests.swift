//
//  PandoraBackgroundTests.swift
//  Pandora
//
//  Settings > Appearance > Window background (issue 3792, desktop#1265):
//  the readability check, what's kept and how a bad value is read back, and
//  a bot's own pick falling back to the Everywhere one.
//

import UIKit
import XCTest
@testable import Pandora

/// An extension of an existing class, so the CI test plan gains no class.
extension ProfileModelDefaultsTests {
    private func backgroundDefaults() throws -> UserDefaults {
        let name = "PandoraBackgroundTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func backgroundFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("background-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: Readability

    func testBackgroundPresetsAndSafeShadesAllRead() {
        for preset in PandoraBackgroundReadability.presets {
            XCTAssertTrue(PandoraBackgroundReadability.gradient(preset.dark.0, preset.dark.1, .dark).reads, preset.id)
            XCTAssertTrue(PandoraBackgroundReadability.gradient(preset.light.0, preset.light.1, .light).reads, preset.id)
        }
        for mode in PandoraBackground.Mode.allCases {
            for shade in PandoraBackgroundReadability.safeShades[mode] ?? [] {
                XCTAssertTrue(PandoraBackgroundReadability.solid(shade, mode).reads, shade)
            }
        }
        // The defaults read too, so nothing is only previewed until it's changed.
        for kind in [PandoraBackground.Kind.solid, .gradient] {
            var background = PandoraBackground()
            background.kind = kind
            for mode in PandoraBackground.Mode.allCases {
                XCTAssertEqual(background.readability(mode)?.reads, true, "\(kind) \(mode)")
            }
        }
        XCTAssertNil(PandoraBackground.hex("#+ABCDE"))
        XCTAssertEqual(PandoraBackground.hex("#abcdef"), "#ABCDEF")
    }

    func testBackgroundLevelsAndSaferShade() {
        // White behind white text is unreadable; a light grey is between.
        XCTAssertEqual(PandoraBackgroundReadability.solid("#FFFFFF", .dark).level, .red)
        XCTAssertEqual(PandoraBackgroundReadability.solid("#000000", .dark).level, .ok)
        let safer = PandoraBackgroundReadability.saferShade("#8899FF", .dark)
        XCTAssertTrue(PandoraBackgroundReadability.solid(safer, .dark).reads)
        let pair = PandoraBackgroundReadability.saferGradient("#FFFFFF", "#CCCCCC", .dark)
        XCTAssertTrue(PandoraBackgroundReadability.gradient(pair.from, pair.to, .dark).reads)
        XCTAssertEqual(PandoraBackgroundReadability.show(4.46), "4.4")
    }

    func testBackgroundUnreadablePickIsOnlyPreviewedUntilAppliedAnyway() {
        var background = PandoraBackground()
        background.kind = .solid
        background.setSolid(.dark, "#F0F0F0")
        XCTAssertFalse(background.isApplied(.dark))
        background.applyAnyway(.dark)
        XCTAssertTrue(background.isApplied(.dark))
        // A change to the color clears it.
        background.setSolid(.dark, "#EEEEEE")
        XCTAssertFalse(background.isApplied(.dark))
        background.applySaferShade(.dark)
        XCTAssertTrue(background.isApplied(.dark))
    }

    func testBackgroundPictureDimsUntilItReads() {
        var picture = PandoraBackground.PicturePick()
        picture.v = 1
        picture.bright = "#FFFFFF"
        picture.dark = "#000000"
        XCTAssertFalse(PandoraBackgroundReadability.picture(picture, dim: 30, .dark).reads)
        let dim = PandoraBackgroundReadability.dimToRead(picture, .dark, from: 30)
        XCTAssertNotNil(dim)
        XCTAssertTrue(PandoraBackgroundReadability.picture(picture, dim: dim ?? 90, .dark).reads)
    }

    // MARK: Kept

    func testBackgroundReadsTheDesktopShapeAndHoldsBadValuesToTheirDefaults() throws {
        let json = """
        {"kind":"gradient","solid":{"dark":{"color":"nope"}},"gradient":{"light":{"from":"#d7e6ff","to":"#FFE3EC","angle":900,"acceptedLowContrast":true}},"picture":{"dim":5,"blur":100,"v":-3}}
        """
        let background = try JSONDecoder().decode(PandoraBackground.self, from: Data(json.utf8))
        XCTAssertEqual(background.kind, .gradient)
        XCTAssertEqual(background.solidPick(.dark).color, "#1D2540")
        XCTAssertEqual(background.gradientPick(.light).from, "#D7E6FF")
        XCTAssertEqual(background.gradientPick(.light).angle, 360)
        // It reads, so "Apply anyway" isn't kept.
        XCTAssertFalse(background.gradientPick(.light).acceptedLowContrast)
        XCTAssertEqual(background.picture.dim, 30)
        XCTAssertEqual(background.picture.blur, 40)
        XCTAssertEqual(background.picture.v, 0)
        let again = try JSONDecoder().decode(PandoraBackground.self, from: JSONEncoder().encode(background))
        XCTAssertEqual(again, background)
    }

    @MainActor
    func testBackgroundBotFallsBackToEverywhereAndForgetsItsOwn() throws {
        let defaults = try backgroundDefaults()
        let folder = backgroundFolder()
        let store = PandoraBackgroundStore(defaults: defaults, folder: folder)
        let dashboard = UUID()
        let atlas = try XCTUnwrap(PandoraBackgroundOwner(dashboard: dashboard, profile: "atlas"))
        let orion = try XCTUnwrap(PandoraBackgroundOwner(dashboard: dashboard, profile: "orion"))
        var everywhere = PandoraBackground()
        everywhere.kind = .solid
        store.saveEverywhere(everywhere)
        XCTAssertEqual(store.shown(for: atlas).kind, .solid)
        try store.giveOwn(atlas)
        var own = try XCTUnwrap(store.own(atlas))
        own.kind = .gradient
        store.save(own, for: atlas)
        XCTAssertEqual(store.shown(for: atlas).kind, .gradient)
        XCTAssertEqual(store.shown(for: orion).kind, .solid)
        XCTAssertEqual(store.shown(for: nil).kind, .solid)
        // The same profile on another dashboard is another bot.
        XCTAssertEqual(store.shown(for: PandoraBackgroundOwner(dashboard: UUID(), profile: "atlas")).kind, .solid)
        XCTAssertEqual(store.owners(on: dashboard), ["atlas"])
        // Read back as kept.
        let reread = PandoraBackgroundStore(defaults: defaults, folder: folder)
        XCTAssertEqual(reread.shown(for: atlas).kind, .gradient)
        store.forget(atlas)
        XCTAssertNil(store.own(atlas))
        XCTAssertNil(defaults.data(forKey: PandoraBackgroundStore.botsKey))
    }

    /// A copy not in memory is read off the main actor: nil first, drawn
    /// once it lands, and a copy that doesn't decode counts as unreadable
    /// (issue 4582).
    @MainActor
    func testBackgroundPictureIsReadOffTheMainActorWhenNotInMemory() async throws {
        let defaults = try backgroundDefaults()
        let folder = backgroundFolder()
        let store = PandoraBackgroundStore(defaults: defaults, folder: folder)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let picture = try store.keepPicture(try XCTUnwrap(image.pngData()), name: "Photo")
        XCTAssertNotNil(store.image(picture.v), "the copy just kept is in memory")

        let reread = PandoraBackgroundStore(defaults: defaults, folder: folder)
        XCTAssertTrue(reread.pictureReadable(picture.v), "on disk, so applied while it's read")
        XCTAssertNil(reread.image(picture.v), "not read in the body")
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while reread.image(picture.v) == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(reread.image(picture.v), "drawn once it lands")

        try Data("not a picture".utf8).write(to: reread.pictureURL(picture.v + 50))
        XCTAssertNil(reread.image(picture.v + 50))
        let gone = ContinuousClock.now.advanced(by: .seconds(5))
        while reread.pictureReadable(picture.v + 50), ContinuousClock.now < gone { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(reread.pictureReadable(picture.v + 50), "a copy that doesn't decode leaves the glow")
    }

    @MainActor
    func testBackgroundPictureIsCopiedForABotAndRemovedWithIt() throws {
        let store = PandoraBackgroundStore(defaults: try backgroundDefaults(), folder: backgroundFolder())
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            UIColor.black.setFill()
            context.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
        }
        let picture = try store.keepPicture(try XCTUnwrap(image.pngData()), name: "Photo")
        XCTAssertTrue(store.hasPicture(picture.v))
        XCTAssertEqual(PandoraBackgroundReadability.rgb(picture.bright).red, 1, accuracy: 0.05)
        XCTAssertEqual(PandoraBackgroundReadability.rgb(picture.dark).red, 0, accuracy: 0.05)
        var everywhere = PandoraBackground()
        everywhere.kind = .picture
        everywhere.picture = picture
        store.saveEverywhere(everywhere)
        let atlas = try XCTUnwrap(PandoraBackgroundOwner(dashboard: UUID(), profile: "atlas"))
        try store.giveOwn(atlas)
        let copy = try XCTUnwrap(store.own(atlas)).picture.v
        XCTAssertNotEqual(copy, picture.v)
        XCTAssertTrue(store.hasPicture(copy))
        store.forget(atlas)
        XCTAssertFalse(store.hasPicture(copy))
        XCTAssertTrue(store.hasPicture(picture.v))
        // A copy that's gone drops the picture: glow again.
        // A bot whose whole pick was a picture that's gone shows the Everywhere one again.
        try store.giveOwn(atlas)
        let second = try XCTUnwrap(store.own(atlas)).picture.v
        store.removePicture(second)
        store.removePicture(picture.v)
        store.dropMissingPictures()
        XCTAssertEqual(store.everywhere.kind, .glow)
        XCTAssertNil(store.own(atlas))
    }

    @MainActor
    func testBackgroundOrphanCopiesAreSweptAtLaunchOnceAMinuteOld() throws {
        let folder = backgroundFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("picture-11.jpg")
        let fresh = folder.appendingPathComponent("picture-12.jpg")
        let other = folder.appendingPathComponent("notes.txt")
        for url in [old, fresh, other] { try Data([1]).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: other.path)
        // A copy a pick names is kept, however old.
        let named = folder.appendingPathComponent("picture-13.jpg")
        try Data([1]).write(to: named)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: named.path)
        let defaults = try backgroundDefaults()
        let owner = try XCTUnwrap(PandoraBackgroundOwner(dashboard: UUID(), profile: "atlas"))
        var everywhere = PandoraBackground()
        everywhere.kind = .picture
        everywhere.picture.v = 13
        var own = PandoraBackground()
        own.kind = .picture
        own.picture.v = 14
        let botCopy = folder.appendingPathComponent("picture-14.jpg")
        try Data([1]).write(to: botCopy)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: botCopy.path)
        // The picks are saved through a store over another folder, so its own launch sweep can't touch these.
        let first = PandoraBackgroundStore(defaults: defaults, folder: backgroundFolder())
        first.saveEverywhere(everywhere)
        first.save(own, for: owner)
        _ = PandoraBackgroundStore(defaults: defaults, folder: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: named.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: botCopy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    @MainActor
    func testBackgroundSweepKeepsEveryCopyWhenThePicksCantBeRead() throws {
        // A pick that won't decode (a newer build's, or a damaged one) may
        // still name a copy, so nothing is swept until the picks read.
        let folder = backgroundFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("picture-21.jpg")
        try Data([1]).write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: copy.path)
        let defaults = try backgroundDefaults()
        defaults.set(Data("not json".utf8), forKey: PandoraBackgroundStore.botsKey)
        let store = PandoraBackgroundStore(defaults: defaults, folder: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(store.everywhere, .glow)
    }
}
