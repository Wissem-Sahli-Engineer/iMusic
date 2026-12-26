import SwiftUI
import Combine
import AppKit

/// Short messages shown at the top of the window: a service that stopped working,
/// a radio that started, and so on.
final class NoticeCenter: ObservableObject {
    static let shared = NoticeCenter()

    struct Notice: Identifiable {
        enum Kind { case info, warning }
        let id: String
        let kind: Kind
        let icon: String
        let title: String
        let message: String
        var actionTitle: String?
        var action: (() -> Void)?
    }

    @Published private(set) var notices: [Notice] = []

    /// Shows a notice, replacing one with the same ID. Info notices hide by themselves.
    func show(_ notice: Notice) {
        if let index = notices.firstIndex(where: { $0.id == notice.id }) {
            notices[index] = notice
        } else {
            notices.append(notice)
        }
        if notice.kind == .info {
            Task {
                try? await Task.sleep(for: .seconds(4))
                dismiss(notice.id)
            }
        }
    }

    /// A message that hides after a few seconds.
    func info(_ title: String, _ message: String = "", icon: String = "info.circle") {
        show(Notice(id: UUID().uuidString, kind: .info, icon: icon, title: title, message: message))
    }

    func dismiss(_ id: String) { notices.removeAll { $0.id == id } }
}

/// Keeps track of which music services work. When one stops answering (while the Mac is online),
/// a message says what still works; when it answers again, the message goes away by itself.
final class ServiceStatus: ObservableObject {
    static let shared = ServiceStatus()

    enum Service: String, CaseIterable {
        case zade = "Zade", deezer = "Deezer", youtube = "YouTube", lyrics = "Lyrics"
    }

    @Published private(set) var down: Set<Service> = []
    private var recheck: Task<Void, Never>?

    /// Call from anywhere, including background threads.
    nonisolated static func report(_ service: Service, error: Error?) {
        let message = error.map(Self.describe)
        Task { @MainActor in shared.update(service, failure: message) }
    }

    /// Wraps a call: records whether it worked, and passes its result or error on.
    nonisolated static func track<T>(_ service: Service, _ work: () async throws -> T) async throws -> T {
        do {
            let result = try await work()
            report(service, error: nil)
            return result
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                report(service, error: error)
            }
            throw error
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if case YTDLPError.notInstalled = error { return "notInstalled" }
        return error.localizedDescription
    }

    private func update(_ service: Service, failure: String?) {
        guard let failure else {
            if down.remove(service) != nil {
                NoticeCenter.shared.dismiss(service.rawValue)
                NoticeCenter.shared.info("\(service.rawValue) is working again", icon: "checkmark.circle")
            }
            return
        }
        // No internet is shown on its own; it isn't the service's fault.
        guard Connectivity.shared.isOnline, !Connectivity.isOfflineError(failure) else { return }
        down.insert(service)
        NoticeCenter.shared.show(notice(for: service, failure: failure))
        scheduleRecheck()
    }

    private func notice(for service: Service, failure: String) -> NoticeCenter.Notice {
        let id = service.rawValue
        switch service {
        case .zade:
            return .init(id: id, kind: .warning, icon: "exclamationmark.icloud", title: "Zade isn’t working right now",
                         message: "Search, Home and full songs may be missing. Deezer, YouTube and your downloads still work.",
                         actionTitle: "Check Again", action: { Task { await self.check(.zade) } })
        case .deezer:
            return .init(id: id, kind: .warning, icon: "exclamationmark.icloud", title: "Deezer isn’t working right now",
                         message: "Some search results and For You picks may be missing. Zade and YouTube still work.",
                         actionTitle: "Check Again", action: { Task { await self.check(.deezer) } })
        case .lyrics:
            return .init(id: id, kind: .warning, icon: "quote.bubble", title: "Lyrics aren’t loading right now",
                         message: "The lyrics service isn’t answering. Downloaded songs still show their saved lyrics.",
                         actionTitle: "Check Again", action: { Task { await self.check(.lyrics) } })
        case .youtube where failure == "notInstalled":
            return .init(id: id, kind: .warning, icon: "wrench.and.screwdriver", title: "YouTube needs yt-dlp",
                         message: "Install it in Terminal with: brew install yt-dlp ffmpeg",
                         actionTitle: "Copy Command", action: {
                             NSPasteboard.general.clearContents()
                             NSPasteboard.general.setString("brew install yt-dlp ffmpeg", forType: .string)
                             NoticeCenter.shared.info("Copied", "Paste it in Terminal and press Return.", icon: "doc.on.doc")
                         })
        case .youtube:
            return .init(id: id, kind: .warning, icon: "play.slash", title: "YouTube isn’t working right now",
                         message: "YouTube often changes; updating yt-dlp usually fixes it. Zade, Deezer and downloads still work.",
                         actionTitle: "Update yt-dlp", action: { Task { await self.updateYTDLP() } })
        }
    }

    // MARK: Checking again

    /// While something is down, checks it again every two minutes.
    private func scheduleRecheck() {
        guard recheck == nil else { return }
        recheck = Task {
            while !down.isEmpty {
                try? await Task.sleep(for: .seconds(120))
                for service in down { await check(service) }
            }
            recheck = nil
        }
    }

    /// A small request to see whether the service answers.
    func check(_ service: Service) async {
        switch service {
        case .zade: _ = try? await ZadeService.search(query: "hello", limit: 1)
        case .deezer: _ = try? await DeezerService.search(query: "hello", limit: 1)
        case .youtube: _ = try? await ServiceStatus.track(.youtube) { try await YouTubeService.runYTDLP(["--version"]) }
        case .lyrics:
            let url = URL(string: "https://lrclib.net/api/search?q=hello")!
            _ = try? await ServiceStatus.track(.lyrics) {
                let (_, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            }
        }
    }

    /// Runs "brew upgrade yt-dlp" and says how it went.
    private func updateYTDLP() async {
        guard let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile(atPath:)) else {
            NoticeCenter.shared.info("Homebrew not found", "Update yt-dlp in Terminal with: brew upgrade yt-dlp", icon: "exclamationmark.triangle")
            return
        }
        NoticeCenter.shared.show(.init(id: "updating", kind: .warning, icon: "arrow.down.circle",
                                       title: "Updating yt-dlp…", message: "This can take a minute."))
        let result = await Task.detached { Result { try YouTubeService.runSync(URL(fileURLWithPath: brew), ["upgrade", "yt-dlp"]) } }.value
        NoticeCenter.shared.dismiss("updating")
        if case .failure = result {
            NoticeCenter.shared.info("Couldn’t update yt-dlp", "Try in Terminal: brew upgrade yt-dlp", icon: "exclamationmark.triangle")
        } else {
            NoticeCenter.shared.info("yt-dlp is up to date", "Checking YouTube again…", icon: "checkmark.circle")
            await check(.youtube)
        }
    }
}

/// The notices, stacked at the top of the main window.
struct NoticeStack: View {
    @ObservedObject private var center = NoticeCenter.shared

    var body: some View {
        VStack(spacing: 8) {
            ForEach(center.notices) { notice in
                NoticeView(notice: notice)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 12)
        .frame(maxWidth: 560)
        .animation(.spring(duration: 0.35), value: center.notices.map(\.id))
    }
}

private struct NoticeView: View {
    let notice: NoticeCenter.Notice

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: notice.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(notice.kind == .warning ? Color.orange : Color.musicAccent)
                .frame(width: 32, height: 32)
                .background((notice.kind == .warning ? Color.orange : Color.musicAccent).opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.system(size: 13, weight: .semibold))
                if !notice.message.isEmpty {
                    Text(notice.message).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if let title = notice.actionTitle, let action = notice.action {
                Button(title, action: action).controlSize(.small)
            }
            Button { NoticeCenter.shared.dismiss(notice.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }
}
