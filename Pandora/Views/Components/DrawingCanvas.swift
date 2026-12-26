//
//  DrawingCanvas.swift
//  Pandora
//
//  Drawing in the composer's attach menu: a sheet to sketch on with the
//  system ink tools, handed back as a white-background picture attached
//  like a Camera photo.
//

import SwiftUI
import PencilKit
import UIKit

struct DrawingCanvas: View {
    /// The sketched picture: the strokes on white, at 2x for a sharp reply.
    let onDone: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var canvas = PKCanvasView()
    @State private var toolPicker = PKToolPicker()

    var body: some View {
        NavigationStack {
            DrawingCanvasRepresentable(canvas: canvas, toolPicker: toolPicker)
                .ignoresSafeArea(.keyboard)
                .navigationTitle(AppLocalization.string("Drawing"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string("Cancel")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppLocalization.string("Done")) {
                            if let image = renderedImage() { onDone(image) }
                            dismiss()
                        }
                        .disabled(canvas.drawing.strokes.isEmpty)
                    }
                }
        }
    }

    /// The strokes on a white page, so the picture reads on any background.
    private func renderedImage() -> UIImage? {
        let bounds = canvas.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let strokes = canvas.drawing.image(from: bounds, scale: 2)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: bounds.size))
            strokes.draw(in: CGRect(origin: .zero, size: bounds.size))
        }
    }
}

private struct DrawingCanvasRepresentable: UIViewRepresentable {
    let canvas: PKCanvasView
    let toolPicker: PKToolPicker

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        toolPicker.setVisible(true, forFirstResponder: uiView)
        toolPicker.addObserver(uiView)
        if !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
        }
    }
}
