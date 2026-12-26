import SwiftUI
import AppKit

/// Stand-ins for things that newer versions of macOS have built in, so iMusic also
/// runs on macOS 14 and later. Newer Macs keep the original look.
extension View {
    /// Liquid Glass on macOS 26 and later, and a frosted background before that.
    @ViewBuilder func glassBackground<S: InsettableShape>(in shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
                .clipShape(shape)
        }
    }

    /// Lets the mini player be moved by dragging anywhere on it.
    @ViewBuilder func dragsMiniPlayer() -> some View {
        if #available(macOS 15, *) {
            gesture(WindowDragGesture())
        } else {
            gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { _ in MiniPlayerController.shared.dragMoved() }
                .onEnded { _ in MiniPlayerController.shared.dragEnded() })
        }
    }

    /// Translates the lyrics on screen when translation is on. Apple's translation needs macOS 15.
    @ViewBuilder func translatesLyrics(of track: Track?) -> some View {
        if #available(macOS 15, *) {
            modifier(LyricsTranslationRunner(track: track))
        } else {
            self
        }
    }
}

extension Color {
    /// This colour with some black mixed in.
    func darkened(by amount: Double) -> Color {
        if #available(macOS 15, *) {
            return mix(with: .black, by: amount)
        }
        guard let color = NSColor(self).usingColorSpace(.sRGB)?.blended(withFraction: amount, of: .black) else { return self }
        return Color(nsColor: color)
    }
}

/// The colour blend behind drawn covers: nine colours, three by three.
struct CoverGradient: View {
    let colors: [Color]

    var body: some View {
        if #available(macOS 15, *) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.45], [0.6, 0.4], [1, 0.55],
                [0, 1], [0.45, 1], [1, 1],
            ], colors: colors)
        } else {
            // The same light top right corner and deep bottom left one.
            LinearGradient(colors: [colors[2], colors[4], colors[6]],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
        }
    }
}
