import SwiftUI
import AppKit

extension NSImage {
    /// A light version of the app icon's note, sized like the other menu bar
    /// icons. As a template, macOS draws it black or white to suit the menu bar.
    static let menuBarNote: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.set()
            let lines = NSBezierPath()
            lines.lineWidth = 1.1
            lines.lineCapStyle = .round
            lines.lineJoinStyle = .round
            // Left stem, slanted beam, right stem, then the lower edge of the beam.
            lines.move(to: NSPoint(x: 5.6, y: 11.9))
            lines.line(to: NSPoint(x: 5.6, y: 3.6))
            lines.line(to: NSPoint(x: 12.8, y: 2.5))
            lines.line(to: NSPoint(x: 12.8, y: 10.8))
            lines.move(to: NSPoint(x: 5.6, y: 4.3))
            lines.line(to: NSPoint(x: 12.8, y: 3.2))
            lines.stroke()

            for center in [NSPoint(x: 4.2, y: 12.0), NSPoint(x: 11.4, y: 10.9)] {
                let head = NSBezierPath(ovalIn: NSRect(x: -1.9, y: -1.45, width: 3.8, height: 2.9))
                let place = NSAffineTransform()
                place.translateX(by: center.x, yBy: center.y)
                place.rotate(byDegrees: -20)
                head.transform(using: place as AffineTransform)
                head.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "iMusic"
        return image
    }()
}

/// What opens when the note in the menu bar is clicked.
struct MenuBarMenu: View {
    @ObservedObject private var player = PlayerManager.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if player.nowPlaying.isEmpty {
            Text("Not Playing")
        } else {
            Text(player.nowPlaying)
            if let track = player.currentTrack { Text(track.displayArtist) }
        }
        Divider()
        Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
            .disabled(player.nowPlaying.isEmpty)
        Button("Next") { player.next() }
            .disabled(!player.hasNext)
        Button("Previous") { player.previous() }
            .disabled(player.nowPlaying.isEmpty)
        Menu("Sleep Timer") { SleepTimerMenu() }
        Divider()
        Button("Mini Player") { MiniPlayerController.shared.toggle() }
        Button("Open iMusic") {
            MiniPlayerController.shared.openMainWindow = { openWindow(id: "main") }
            MiniPlayerController.shared.returnToMainWindow()
        }
        Divider()
        Button("Quit iMusic") { NSApp.terminate(nil) }
    }
}
