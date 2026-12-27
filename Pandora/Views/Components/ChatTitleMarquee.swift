//
//  ChatTitleMarquee.swift
//  Pandora
//
//  The chat's title capsule when the title is longer than the room the
//  navigation bar leaves it: a long title used to stop at "…" with no way to
//  read the rest. Here it waits at its start, slides to its end, waits, and
//  comes back, with the cut edge fading, so the whole title can be read.
//  A title that fits stays still in the plain capsule (ChatTitleControl).
//

import SwiftUI

/// A title capsule that glides its text sideways when the title overflows
/// the room it is given. Sized by the proposal it receives — the width
/// between Back and the conversation menu — like the plain capsule.
struct ChatTitleMarquee: View {
    let title: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The title's own width, measured off the text at its full length.
    @State private var titleWidth: CGFloat = 0
    /// The width the bar leaves the text inside the capsule.
    @State private var room: CGFloat = 0
    /// How far the title has slid left: 0 shows its beginning, negative
    /// values show later parts of it.
    @State private var slide: CGFloat = 0

    /// The capsule's horizontal padding, matching the plain title's 12.
    private static let inset: CGFloat = 12
    /// How wide the fade is at an edge where the title runs on beyond.
    /// Kept well under one glyph: a subheadline character is about 15 pt
    /// wide, so a 14 pt fade wiped the cut character out completely and
    /// the title looked like it started and ended mid-word. At 6 pt only
    /// the clipped sliver dims and the edge character stays readable.
    private static let fade: CGFloat = 6
    /// How long the title rests at each end before moving again.
    private static let hold: Duration = .seconds(1.2)
    /// How fast it slides, in points a second.
    private static let speed: Double = 26

    /// The title's own line height, so the capsule keeps the plain one's
    /// shape (subheadline is 20 pt at the default text size).
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    /// How far the title has to move for its end to come into view.
    private var travel: CGFloat { max(titleWidth - room, 0) }
    /// Whether the title is longer than the room it has.
    private var overflows: Bool { room > 0.5 && travel > 0.5 }
    /// The slide runs only when there is something to slide to and the
    /// person hasn't asked for less motion.
    private var isMoving: Bool { overflows && !reduceMotion }

    var body: some View {
        GeometryReader { proxy in
            let visible = max(proxy.size.width, 0)
            Group {
                if reduceMotion {
                    // No slide to give: shrink the title to fit instead, so
                    // it can still be read whole at the accessibility sizes.
                    Text(title)
                        .scaledFont(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    slidingTitle(visible: visible)
                }
            }
            // GeometryReader pins its content to the top-leading corner, so
            // without this the title rides at the top of the capsule while
            // the plain capsule's title (same 7 pt vertical padding) is
            // centred. Hand the content the reader's full height, left
            // aligned and vertically centred.
            .frame(width: visible, height: proxy.size.height, alignment: .leading)
            .onAppear { room = visible }
            .onChange(of: visible) { _, new in room = new }
        }
        .frame(height: lineHeight + 14)
        .padding(.horizontal, Self.inset)
        .conduitGlassSurface(cornerRadius: 16, tint: .conduitAccent.opacity(0.06))
        // The navigation bar doesn't grow; touch and hold shows it large.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task(id: motionKey) { await glide() }
    }

    /// The text itself at its full length, shifted by `slide` and cut to the
    /// room it has, with a fade on whichever edges run on beyond.
    private func slidingTitle(visible: CGFloat) -> some View {
        Text(title)
            .scaledFont(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            // Measured before it is moved or cut: the full length decides
            // whether there is anything to glide to.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if abs(titleWidth - width) > 0.5 { titleWidth = width }
            }
            .offset(x: slide)
            .frame(width: visible, alignment: .leading)
            .clipped()
            .mask { edgeFade(visible: visible) }
    }

    /// The fade over the text at each edge where more of the title lies
    /// beyond: the leading edge fades only once the slide has been pulled
    /// past the title's start, the trailing edge only while its end is still
    /// out of view.
    private func edgeFade(visible: CGFloat) -> some View {
        let distance = max(titleWidth - visible, 0)
        let leading: Double = distance > 0 ? min(1, max(0, Double(-slide) / Double(Self.fade))) : 0
        let trailing: Double = distance > 0 ? min(1, max(0, Double(distance + slide) / Double(Self.fade))) : 0
        return HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
                .opacity(leading)
            Rectangle()
                .fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
                .opacity(trailing)
        }
    }

    /// Restarts the slide when the title or the room changes, or when the
    /// motion setting flips.
    private var motionKey: String {
        "\(isMoving ? 1 : 0)|\(Int(travel.rounded()))|\(title)"
    }

    /// One reading of the title: rest, slide to its end, rest, slide back,
    /// and on until the view goes away or the task is cancelled.
    @MainActor
    private func glide() async {
        guard isMoving else {
            if slide != 0 { slide = 0 }
            return
        }
        let distance = travel
        let scroll = max(Double(distance) / Self.speed, 0.6)
        // Always beginning at the start of the title, even after a resize.
        slide = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.hold)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: scroll)) { slide = -distance }
            try? await Task.sleep(for: .seconds(scroll))
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: Self.hold)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: scroll)) { slide = 0 }
            try? await Task.sleep(for: .seconds(scroll))
        }
    }
}
