import SwiftUI
import Combine
import Sparkle

/// Keeps iMusic up to date with Sparkle: it looks for a new version once a day and installs it
/// when iMusic quits. Updates must be signed with the private key that matches SUPublicEDKey
/// in iMusic-Info.plist, so nobody else can send one.
final class Updater: ObservableObject {
    static let shared = Updater()

    private let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    /// False while a check is already running.
    @Published private(set) var canCheck = false

    private init() {
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    /// Builds run from Xcode don't update, or a release would replace the one being worked on.
    func start() {
        #if !DEBUG
        controller.startUpdater()
        #endif
    }

    func check() { controller.checkForUpdates(nil) }

    var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var installsAutomatically: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// "Check for Updates…" in the iMusic menu.
struct UpdateMenuItem: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Button("Check for Updates…") { updater.check() }.disabled(!updater.canCheck)
    }
}

/// The updates part of Settings.
struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Section {
            LabeledContent("iMusic \(updater.version)") {
                Button("Check for Updates…") { updater.check() }.disabled(!updater.canCheck)
            }
            Toggle("Check Automatically", isOn: $updater.checksAutomatically)
            Toggle("Install Automatically", isOn: $updater.installsAutomatically)
                .disabled(!updater.checksAutomatically)
        } header: {
            Text("Updates")
        } footer: {
            Text("iMusic looks for a new version once a day. New versions are installed when you quit iMusic.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
