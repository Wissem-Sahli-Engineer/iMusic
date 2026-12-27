import Foundation
import CryptoKit

/// The helper programs iMusic uses for YouTube, downloaded by iMusic itself so nobody needs Homebrew:
/// - yt-dlp, which searches YouTube and fetches the audio;
/// - Deno, a JavaScript runtime that yt-dlp needs to keep working with YouTube.
/// Both come from their official GitHub releases, are checked against the official checksums,
/// and live in ~/Library/Application Support/iMusic/Tools, where they can be updated
/// without touching the app (and its signature).
nonisolated enum Tools {
    static let folder = URL.applicationSupportDirectory.appending(path: "iMusic/Tools", directoryHint: .isDirectory)

    struct Tool: Sendable {
        /// The name shown in messages, and the start of its folder names inside Tools.
        let name: String
        let zip: URL
        /// The program inside the unzipped folder.
        let executable: String
        /// Returns the official SHA-256 of the zip, as hex.
        let checksum: @Sendable () async throws -> String

        /// Each version has its own folder, and this small file names the one to use. Updating only
        /// rewrites the file, so a download that is still running keeps its version.
        var currentFile: URL { Tools.folder.appending(path: name + ".current") }
        var directory: URL {
            let current = try? String(contentsOf: currentFile, encoding: .utf8)
            return Tools.folder.appending(path: current ?? name, directoryHint: .isDirectory)
        }
        var path: URL { directory.appending(path: executable) }
        var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: path.path) }
        /// The checksum of the zip that is installed, to know when a newer one is out.
        var installedChecksum: String? {
            try? String(contentsOf: directory.appending(path: ".zip-sha256"), encoding: .utf8)
        }
    }

    /// The folder version starts in about a second; the single-file one unpacks itself
    /// on every run and takes about ten. It runs on both Apple Silicon and Intel.
    static let ytDLP = Tool(
        name: "yt-dlp",
        zip: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos.zip")!,
        executable: "yt-dlp_macos",
        checksum: {
            let sums = try await text(from: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!)
            // Lines look like "<hash>  yt-dlp_macos.zip".
            guard let line = sums.split(whereSeparator: \.isNewline).first(where: { $0.hasSuffix(" yt-dlp_macos.zip") }),
                  let hash = line.split(separator: " ").first else { throw ToolError.noChecksum }
            return String(hash).lowercased()
        })

    static let deno: Tool = {
        #if arch(arm64)
        let file = "deno-aarch64-apple-darwin.zip"
        #else
        let file = "deno-x86_64-apple-darwin.zip"
        #endif
        let base = "https://github.com/denoland/deno/releases/latest/download/"
        return Tool(
            name: "deno",
            zip: URL(string: base + file)!,
            executable: "deno",
            checksum: {
                // "<hash>  deno-…-apple-darwin.zip"
                let line = try await text(from: URL(string: base + file + ".sha256sum")!)
                guard let hash = line.split(whereSeparator: \.isWhitespace).first, hash.count == 64 else {
                    throw ToolError.noChecksum
                }
                return String(hash).lowercased()
            })
    }()

    enum ToolError: LocalizedError {
        case noChecksum, badChecksum, missingProgram
        var errorDescription: String? {
            switch self {
            case .noChecksum: "the official checksum couldn’t be read"
            case .badChecksum: "the download didn’t match the official checksum, so it wasn’t used"
            case .missingProgram: "the download didn’t contain the program"
            }
        }
    }

    private static func text(from url: URL) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Downloads, checks and unzips a tool, then switches to it. The old version stays for whatever
    /// is still using it; see `removeOldVersions`.
    /// `progress` gets the bytes received so far and the total, while downloading.
    static func install(_ tool: Tool, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        let expected = try await tool.checksum()
        let (zip, response) = try await URLSession.shared.download(from: tool.zip,
                                                                   delegate: DownloadProgress(report: progress))
        defer { try? FileManager.default.removeItem(at: zip) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }

        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw ToolError.badChecksum }

        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appending(path: ".\(tool.name)-new", directoryHint: .isDirectory)
        try? files.removeItem(at: staging)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        _ = try YouTubeService.runSync(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, staging.path])

        let program = staging.appending(path: tool.executable)
        guard files.fileExists(atPath: program.path) else { throw ToolError.missingProgram }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        // Downloads made by the app aren't quarantined, but clear it in case macOS added it.
        _ = try? YouTubeService.runSync(URL(fileURLWithPath: "/usr/bin/xattr"), ["-cr", staging.path])
        try expected.write(to: staging.appending(path: ".zip-sha256"), atomically: true, encoding: .utf8)
        // The first run is slow while macOS checks the new files; do it now, not on the first search.
        _ = try? YouTubeService.runSync(program, ["--version"])

        let version = "\(tool.name)-\(expected.prefix(12))"
        let target = folder.appending(path: version, directoryHint: .isDirectory)
        // Only there already if it was damaged, or left by an install that didn't finish.
        try? files.removeItem(at: target)
        try files.moveItem(at: staging, to: target)
        try version.write(to: tool.currentFile, atomically: true, encoding: .utf8)
    }

    /// Deletes replaced versions, a day after the switch so nothing can still be using them.
    static func removeOldVersions() {
        let files = FileManager.default
        for tool in [ytDLP, deno] where tool.isInstalled {
            guard let switched = (try? files.attributesOfItem(atPath: tool.currentFile.path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(switched) > 86_400,
                  let names = try? files.contentsOfDirectory(atPath: folder.path) else { continue }
            let current = tool.directory.lastPathComponent
            for name in names where name != current && (name == tool.name || name.hasPrefix(tool.name + "-")) {
                try? files.removeItem(at: folder.appending(path: name))
            }
        }
    }
}

/// Follows a download's bytes, for the progress bar.
nonisolated private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: (@Sendable (Int64, Int64) -> Void)?
    private var observation: NSKeyValueObservation?
    private var lastPercent = -1

    init(report: (@Sendable (Int64, Int64) -> Void)?) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let report else { return }
        observation = task.progress.observe(\.completedUnitCount) { [weak self] _, _ in
            guard let self else { return }
            let total = task.countOfBytesExpectedToReceive, done = task.countOfBytesReceived
            guard total > 0 else { return }
            // Only when the percentage changes, so the screen isn't redrawn thousands of times.
            let percent = Int(done * 100 / total)
            guard percent != lastPercent else { return }
            lastPercent = percent
            report(done, total)
        }
    }
}

/// Makes sure the tools are there when YouTube is used, and keeps them up to date:
/// once a week, and sooner when YouTube stops working (a newer yt-dlp usually fixes it).
actor ToolInstaller {
    static let shared = ToolInstaller()

    private var installing: [String: Task<Void, Error>] = [:]
    private let checkedKey = "toolsCheckedAt"
    /// True while the first yt-dlp download runs, so its message can show progress.
    private var settingUp = false
    private var removedOldVersions = false

    /// yt-dlp's location. iMusic's own copy if it has one; otherwise a yt-dlp the person
    /// installed themselves (with Homebrew, say); otherwise it's downloaded (about 55 MB, once).
    func ytDLP() async throws -> URL {
        if !removedOldVersions {
            removedOldVersions = true
            Tools.removeOldVersions()
        }
        if Tools.ytDLP.isInstalled {
            updateInBackground(olderThan: 7 * 86_400)
            if !Tools.deno.isInstalled, YouTubeService.systemDeno() == nil { installInBackground(Tools.deno) }
            return Tools.ytDLP.path
        }
        if let theirs = YouTubeService.homebrewYTDLP() { return theirs }

        settingUp = true
        await showSetup(progress: nil, detail: "Getting ready…")
        defer {
            // Progress updates still on their way are ignored from here on.
            settingUp = false
            Task { @MainActor in NoticeCenter.shared.dismiss("tools") }
        }
        try await install(Tools.ytDLP) { done, total in
            let detail = "\(Self.megabytes(done)) of \(Self.megabytes(total)) MB"
            Task { await self.showSetup(progress: Double(done) / Double(total), detail: detail) }
        }
        UserDefaults.standard.set(Date(), forKey: checkedKey)
        // Deno isn't needed to start; it's fetched quietly afterwards, unless they have one.
        if YouTubeService.systemDeno() == nil { installInBackground(Tools.deno) }
        return Tools.ytDLP.path
    }

    /// The setup message, with a progress bar while yt-dlp downloads.
    private func showSetup(progress: Double?, detail: String) async {
        guard settingUp else { return }
        await MainActor.run {
            NoticeCenter.shared.show(.init(id: "tools", kind: .warning, icon: "arrow.down.circle",
                                           title: "Setting up YouTube…",
                                           message: "Downloading yt-dlp, which iMusic uses for YouTube. This happens only once. \(detail)",
                                           progress: progress))
        }
    }

    private static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.0f", Double(bytes) / 1_048_576)
    }

    enum UpdateResult { case updated, upToDate, failed }

    /// The update running because YouTube broke, so everyone who needs it waits for the same one.
    private var fixing: Task<UpdateResult, Never>?
    private var lastFix: (date: Date, result: UpdateResult)?

    /// Called when YouTube stops working: gets the newest yt-dlp (and Deno).
    /// Someone using their own yt-dlp gets iMusic's up-to-date copy instead, since theirs may be old.
    /// Looks at most every 6 hours, or 10 minutes after a failed try, unless `force` is set.
    /// `started` is when the thing that failed began: an update since then counts as new for it.
    func fixYouTube(started: Date = .now, force: Bool = false) async -> UpdateResult {
        if let fixing { return await fixing.value }
        if let lastFix {
            if lastFix.result == .updated, lastFix.date > started { return .updated }
            let wait: TimeInterval = lastFix.result == .failed ? 600 : 6 * 3600
            if !force, Date().timeIntervalSince(lastFix.date) < wait {
                return lastFix.result == .failed ? .failed : .upToDate
            }
        }
        let task = Task { () -> UpdateResult in
            guard Tools.ytDLP.isInstalled else {
                return (try? await install(Tools.ytDLP)) != nil ? .updated : .failed
            }
            return await update(force: true)
        }
        fixing = task
        let result = await task.value
        fixing = nil
        lastFix = (.now, result)
        return result
    }

    /// Installs newer versions when they're out.
    @discardableResult
    func update(force: Bool = false) async -> UpdateResult {
        var changed = false, failed = false, ytDLPFailed = false
        // Deno only if iMusic installed it, or there's none on the Mac.
        let tools = Tools.deno.isInstalled || YouTubeService.systemDeno() == nil ? [Tools.ytDLP, Tools.deno] : [Tools.ytDLP]
        for tool in tools where force || tool.isInstalled {
            do {
                let latest = try await tool.checksum()
                if latest != tool.installedChecksum || !tool.isInstalled {
                    try await install(tool)
                    changed = true
                }
            } catch {
                failed = true
                if tool.name == Tools.ytDLP.name { ytDLPFailed = true }
            }
        }
        UserDefaults.standard.set(Date(), forKey: checkedKey)
        // A new Deno alone doesn't make up for a yt-dlp that couldn't be updated.
        if ytDLPFailed { return .failed }
        return changed ? .updated : failed ? .failed : .upToDate
    }

    private func updateInBackground(olderThan seconds: TimeInterval) {
        let last = UserDefaults.standard.object(forKey: checkedKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > seconds else { return }
        UserDefaults.standard.set(Date(), forKey: checkedKey) // don't start twice
        Task { await update() }
    }

    private func installInBackground(_ tool: Tools.Tool) {
        guard installing[tool.name] == nil else { return }
        Task { try? await install(tool) }
    }

    /// One install per tool at a time; a second caller waits for the first.
    private func install(_ tool: Tools.Tool, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        if let running = installing[tool.name] { return try await running.value }
        let task = Task { try await Tools.install(tool, progress: progress) }
        installing[tool.name] = task
        defer { installing[tool.name] = nil }
        try await task.value
    }

}
