import SwiftUI
import AppKit
import Combine

/// The person's choices from Settings, saved between launches.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance"); applyAppearance() }
    }
    /// Draws collection covers in black on white, like the app icon.
    @Published var classicCovers: Bool {
        didSet { defaults.set(classicCovers, forKey: "classicCovers") }
    }
    @Published var accent: AccentChoice {
        didSet { defaults.set(accent.rawValue, forKey: "accentColor") }
    }
    @Published var quality: AudioQuality {
        didSet { defaults.set(quality.rawValue, forKey: "downloadQuality") }
    }
    /// Equalizer preset for everything played in the app.
    @Published var equalizer: EQPreset {
        didSet { defaults.set(equalizer.rawValue, forKey: "equalizer"); EqualizerState.shared.set(equalizer.gains) }
    }
    /// Karaoke mode: the singer is turned down and lyrics light up word by word.
    /// Starts off at each launch, so the voice is never missing by surprise.
    @Published var karaoke = false {
        didSet { EqualizerState.shared.karaoke = karaoke }
    }
    @Published var windowSize: WindowSize {
        didSet { defaults.set(windowSize.rawValue, forKey: "windowSize") }
    }

    private init() {
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        classicCovers = defaults.object(forKey: "classicCovers") as? Bool ?? true
        accent = AccentChoice(rawValue: defaults.string(forKey: "accentColor") ?? "") ?? .pink
        quality = AudioQuality(rawValue: defaults.integer(forKey: "downloadQuality")) ?? .high
        windowSize = WindowSize(rawValue: defaults.string(forKey: "windowSize") ?? "") ?? .standard
        equalizer = EQPreset(rawValue: defaults.string(forKey: "equalizer") ?? "") ?? .flat
        EqualizerState.shared.set(equalizer.gains)
    }

    /// Light or dark for every window, menus included.
    func applyAppearance() {
        NSApplication.shared.appearance = appearance.nsAppearance
    }

    /// Resizes the main window, keeping it centred where it is.
    func applyWindowSize() {
        guard let window = NSApplication.shared.windows.first(where: {
            $0.identifier?.rawValue.hasPrefix("main") == true
        }) ?? NSApplication.shared.mainWindow, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame: CGRect
        if let size = windowSize.size {
            let width = min(size.width, visible.width), height = min(size.height, visible.height)
            frame = CGRect(x: window.frame.midX - width / 2, y: window.frame.midY - height / 2, width: width, height: height)
            // Keep it on screen.
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)
        } else {
            frame = visible
        }
        window.setFrame(frame, display: true, animate: true)
    }
}

// MARK: Choices

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }

    var name: String {
        switch self {
        case .system: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case pink, red, orange, yellow, green, mint, teal, blue, indigo, purple, graphite
    var id: Self { self }

    var name: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .pink: Color(red: 0.98, green: 0.18, blue: 0.33) // iMusic's original colour
        case .red: Color(red: 0.92, green: 0.2, blue: 0.2)
        case .orange: .orange
        case .yellow: Color(red: 0.95, green: 0.72, blue: 0.0)
        case .green: Color(red: 0.2, green: 0.75, blue: 0.35)
        case .mint: .mint
        case .teal: .teal
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .graphite: .gray
        }
    }
}

/// How good downloads sound, and so how much space they take.
enum AudioQuality: Int, CaseIterable, Identifiable {
    case high = 320, balanced = 160, spaceSaver = 96
    var id: Self { self }

    var name: String {
        switch self {
        case .high: "High Quality"
        case .balanced: "Balanced"
        case .spaceSaver: "Space Saver"
        }
    }

    var explanation: String {
        switch self {
        case .high: "320 kbps. The best sound, for good headphones or speakers. About 9 MB for a 4-minute song."
        case .balanced: "160 kbps. Sounds great on most headphones and uses half the space. About 5 MB per song."
        case .spaceSaver: "96 kbps. Fine for laptop speakers and casual listening, and fits the most songs. About 3 MB per song."
        }
    }

    /// Zade links end in "_320.mp4"; the same song is offered at "_160" and "_96".
    func zadeLink(_ link: String) -> String {
        link.replacing(/_(320|160|96|48)\.mp4/, with: "_\(rawValue).mp4")
    }
}

enum WindowSize: String, CaseIterable, Identifiable {
    case compact, standard, large, fill
    var id: Self { self }

    var name: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .large: "Large"
        case .fill: "Fill Screen"
        }
    }

    var explanation: String {
        switch self {
        case .compact: "A small window that leaves room for other apps beside it."
        case .standard: "The usual size, with room for the sidebar and long song lists."
        case .large: "More songs and bigger covers on screen at once."
        case .fill: "Uses all the space on the screen, without going full screen."
        }
    }

    /// Nil for Fill Screen, which depends on the display.
    var size: CGSize? {
        switch self {
        case .compact: CGSize(width: 900, height: 600)
        case .standard: CGSize(width: 1180, height: 760)
        case .large: CGSize(width: 1440, height: 900)
        case .fill: nil
        }
    }
}
