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
        /// 0 to 1, shown as a bar under the message.
        var progress: Double?
    }

    /// Notices the person closed, and when, so the same problem doesn't pop up again right away.
    private var closed: [String: Date] = [:]

    /// The person clicked the close button.
    func close(_ id: String) {
        closed[id] = .now
        dismiss(id)
    }

    func wasClosedRecently(_ id: String) -> Bool {
        closed[id].map { Date().timeIntervalSince($0) < 30 * 60 } ?? false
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

    func isShowing(_ id: String) -> Bool { notices.contains { $0.id == id } }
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
    /// Failures in a row. One failed request is often a hiccup, so a message needs two.
    private var streak: [Service: Int] = [:]
    /// True when iMusic couldn't get the newest yt-dlp, so the message doesn't claim it's up to date.
    private var fixFailed = false

    /// Call from anywhere, including background threads.
    /// `background` is for iMusic's own quiet checks, which never bring a closed message back.
    nonisolated static func report(_ service: Service, error: Error?, background: Bool = isBackgroundCheck) {
        let message = error.map(Self.describe)
        Task { @MainActor in shared.update(service, failure: message, background: background) }
    }

    /// Wraps a call: records whether it worked, and passes its result or error on.
    /// `provesItWorks` is false for calls that can succeed while the service is broken.
    nonisolated static func track<T>(_ service: Service, provesItWorks: Bool = true,
                                     _ work: () async throws -> T) async throws -> T {
        do {
            let result = try await work()
            if provesItWorks { report(service, error: nil) }
            return result
        } catch {
            if case YTDLPError.videoProblem = error {
                // Only this video can't be used, which says nothing about YouTube itself.
            } else if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                report(service, error: error)
            }
            throw error
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if case YTDLPError.notInstalled = error { return "notInstalled" }
        return error.localizedDescription
    }

    private func update(_ service: Service, failure: String?, background: Bool) {
        guard let failure else {
            streak[service] = 0
            if down.remove(service) != nil {
                NoticeCenter.shared.dismiss(service.rawValue)
                NoticeCenter.shared.info("\(service.rawValue) is working again", icon: "checkmark.circle")
            }
            return
        }
        // No internet is shown on its own; it isn't the service's fault.
        guard Connectivity.shared.isOnline, !Connectivity.isOfflineError(failure) else { return }
        streak[service, default: 0] += 1
        let isSetup = failure == "notInstalled"
        if down.contains(service) {
            // Still broken, and the person just tried to use it again: remind them, once.
            // iMusic's own checks stay quiet.
            if !background, !NoticeCenter.shared.isShowing(service.rawValue) {
                NoticeCenter.shared.show(service == .youtube && !isSetup ? youTubeWaiting : notice(for: service, failure: failure))
            }
            return
        }
        guard streak[service, default: 0] >= 2 || isSetup else { return }
        down.insert(service)
        // Closed by the person in the last half hour: stay quiet, but keep checking.
        if !NoticeCenter.shared.wasClosedRecently(service.rawValue) {
            NoticeCenter.shared.show(notice(for: service, failure: failure))
        }
        if service == .youtube, !isSetup { Task { await tryToFixYouTube() } }
        scheduleRecheck()
    }

    /// YouTube changes often, and a newer yt-dlp is the usual fix. iMusic gets it by itself,
    /// at most every 6 hours. If that's not it, the problem is on YouTube's side: the message
    /// says so, and iMusic keeps checking quietly. There's never an update button to press.
    private func tryToFixYouTube(force: Bool = false) async {
        let result = await ToolInstaller.shared.fixYouTube(force: force)
        fixFailed = result == .failed
        if result == .updated || force { await check(.youtube, background: !force) }
        if down.contains(.youtube) { showYouTubeWaiting() }
    }

    /// Updates the message if it's on screen; a closed one stays closed.
    private func showYouTubeWaiting() {
        guard NoticeCenter.shared.isShowing(Service.youtube.rawValue) else { return }
        NoticeCenter.shared.show(youTubeWaiting)
    }

    private var youTubeWaiting: NoticeCenter.Notice {
        if fixFailed {
            return .init(id: Service.youtube.rawValue, kind: .warning, icon: "play.slash", title: "YouTube isn’t working right now",
                         message: "iMusic couldn’t download the update that may fix it. Check your internet connection and try again. Zade, Deezer and downloads still work.",
                         actionTitle: "Try Again", action: { Task { await self.tryToFixYouTube(force: true) } })
        }
        return .init(id: Service.youtube.rawValue, kind: .warning, icon: "play.slash", title: "YouTube isn’t working right now",
              message: "iMusic is up to date, so this is most likely a problem on YouTube’s side. iMusic will keep trying by itself. Zade, Deezer and downloads still work.",
              actionTitle: "Try Again", action: { Task { await self.check(.youtube, background: false) } })
    }

    private func notice(for service: Service, failure: String) -> NoticeCenter.Notice {
        let id = service.rawValue
        switch service {
        case .zade:
            return .init(id: id, kind: .warning, icon: "exclamationmark.icloud", title: "Zade isn’t working right now",
                         message: "Search, Home and full songs may be missing. Deezer, YouTube and your downloads still work.",
                         actionTitle: "Check Again", action: { Task { await self.check(.zade, background: false) } })
        case .deezer:
            return .init(id: id, kind: .warning, icon: "exclamationmark.icloud", title: "Deezer isn’t working right now",
                         message: "Some search results and For You picks may be missing. Zade and YouTube still work.",
                         actionTitle: "Check Again", action: { Task { await self.check(.deezer, background: false) } })
        case .lyrics:
            return .init(id: id, kind: .warning, icon: "quote.bubble", title: "Lyrics aren’t loading right now",
                         message: "The lyrics service isn’t answering. Downloaded songs still show their saved lyrics.",
                         actionTitle: "Check Again", action: { Task { await self.check(.lyrics, background: false) } })
        case .youtube where failure == "notInstalled":
            return .init(id: id, kind: .warning, icon: "arrow.down.circle", title: "YouTube couldn’t be set up",
                         message: "iMusic downloads what it needs for YouTube the first time you use it. Check your internet connection and try again.",
                         actionTitle: "Try Again", action: { Task { await self.check(.youtube, background: false) } })
        case .youtube:
            return .init(id: id, kind: .warning, icon: "play.slash", title: "YouTube isn’t working right now",
                         message: "YouTube changes often. iMusic is checking for a fix by itself. Zade, Deezer and downloads still work.")
        }
    }

    // MARK: Checking again

    /// While something is down, checks it again every two minutes.
    private func scheduleRecheck() {
        guard recheck == nil else { return }
        recheck = Task {
            while !down.isEmpty {
                try? await Task.sleep(for: .seconds(120))
                for service in down { await check(service, background: true) }
            }
            recheck = nil
        }
    }

    /// A small request to see whether the service answers.
    /// `background`: a quiet check by iMusic, as opposed to the person pressing "Try Again".
    func check(_ service: Service, background: Bool = true) async {
        await Self.$isBackgroundCheck.withValue(background) { await run(service) }
    }

    /// Set during iMusic's own checks, so every report made inside them is marked as quiet.
    @TaskLocal nonisolated static var isBackgroundCheck = false

    private func run(_ service: Service) async {
        switch service {
        case .zade: _ = try? await ZadeService.search(query: "hello", limit: 1)
        case .deezer: _ = try? await DeezerService.search(query: "hello", limit: 1)
        case .youtube: _ = try? await YouTubeService.checkVideo()
        case .lyrics:
            let url = URL(string: "https://lrclib.net/api/search?q=hello")!
            _ = try? await ServiceStatus.track(.lyrics) {
                let (_, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            }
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
                if let progress = notice.progress {
                    ProgressView(value: progress).tint(Color.musicAccent).padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            if let title = notice.actionTitle, let action = notice.action {
                Button(title, action: action).controlSize(.small)
            }
            Button { NoticeCenter.shared.close(notice.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassBackground(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }
}
