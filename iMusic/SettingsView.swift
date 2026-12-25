import SwiftUI
import AppKit

/// How much disk space My Music uses. On the same disk, macOS lets a copied song
/// share storage with the original file, so the real cost is often far below the size.
nonisolated struct MusicSpace: Equatable, Sendable {
    /// The size of all the songs.
    var total: Int64 = 0
    /// The part stored only for iMusic, which is what removing the songs would free.
    var extra: Int64 = 0

    var explanation: String {
        let shared = total - extra
        if shared * 20 < total {
            return "iMusic keeps its own copy of each song. Songs you remove from My Music go to the Trash, and emptying it frees their space."
        }
        if extra * 100 < total {
            return "These songs share storage with other copies on this Mac, such as your original files, so they take almost no extra space. If you delete those, iMusic’s copies keep the space."
        }
        return "Some of these songs share storage with other copies on this Mac, such as your original files. Only the extra space is used just for iMusic."
    }

    @concurrent
    static func measure(_ files: [URL]) async -> MusicSpace {
        files.reduce(into: MusicSpace()) { space, file in
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            space.total += size
            // Disk space comes in blocks, so a small file can take slightly more than its size.
            space.extra += min(unshared(file) ?? size, size)
        }
    }

    /// Bytes of a file that no other file shares, or nil if the disk can't tell.
    private static func unshared(_ file: URL) -> Int64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var answer = [UInt8](repeating: 0, count: 12) // a 4-byte length, then the 8-byte size
        guard getattrlist(file.path, &request, &answer, answer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return answer.withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self) == 12 ? $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) : nil
        }
    }
}

/// The Settings window, opened with Command-comma.
struct SettingsView: View {
    @ObservedObject private var music = MyMusic.shared
    @State private var space: MusicSpace?

    var body: some View {
        Form {
            Section {
                LabeledContent("Songs", value: music.songs.count.formatted())
                LabeledContent("Size of songs", value: size(space?.total))
                LabeledContent("Extra space used on this Mac", value: size(space?.extra))
            } header: {
                Text("My Music")
            } footer: {
                if let space, space.total > 0 {
                    Text(space.explanation).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: music.songs.count) { await update() }
        // Deleting an original in Finder changes how much is shared.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await update() }
        }
    }

    private func size(_ bytes: Int64?) -> String {
        bytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…"
    }

    private func update() async {
        let files = music.tracks.compactMap(MyMusic.file)
        space = await MusicSpace.measure(files)
    }
}
