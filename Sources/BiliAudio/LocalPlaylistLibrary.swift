import BiliCore
import Combine
import Foundation

@MainActor
final class LocalPlaylistLibrary: ObservableObject {
    private struct Snapshot: Codable {
        let version: Int
        let playlists: [LocalPlaylist]
    }
    @Published private(set) var playlists: [LocalPlaylist] = []
    @Published private(set) var error: String?
    private static let maximumFileSize = 8 * 1024 * 1024
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("playlists.json") }

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("BiliAudio/LocalPlaylists", isDirectory: true)) {
        self.directory = directory
        reload()
    }

    func reload() {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: Self.maximumFileSize + 1) ?? Data()
            guard data.count <= Self.maximumFileSize else { throw BiliError.message("本机歌单文件过大，最多支持 8 MB。") }
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            guard snapshot.version == 1 else { throw BiliError.message("歌单文件版本不受支持，请使用保存它的应用版本。") }
            try validate(snapshot.playlists)
            playlists = snapshot.playlists; error = nil
        } catch let failure as CocoaError where failure.code == .fileNoSuchFile || failure.code == .fileReadNoSuchFile {
            playlists = []; error = nil
        } catch {
            self.error = "未能读取本机歌单，原文件已保留，修复后请重试：" + error.localizedDescription
        }
    }

    @discardableResult
    func create(name: String, track: LocalPlaylistTrack? = nil) throws -> UUID {
        let playlist = LocalPlaylist(name: name.trimmingCharacters(in: .whitespacesAndNewlines), tracks: track.map { [$0] } ?? [])
        try save(playlists + [playlist])
        return playlist.id
    }

    func rename(_ id: UUID, name: String) throws {
        var next = playlists
        next[try index(id)].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try save(next)
    }

    func delete(_ id: UUID) throws {
        var next = playlists
        next.remove(at: try index(id))
        try save(next)
    }

    @discardableResult
    func add(_ track: LocalPlaylistTrack, to id: UUID) throws -> Bool {
        let position = try index(id)
        guard !playlists[position].tracks.contains(where: { $0.id == track.id }) else { return false }
        var next = playlists
        next[position].tracks.append(track)
        try save(next)
        return true
    }

    func removeTracks(from id: UUID, at offsets: IndexSet) throws {
        let position = try index(id)
        guard offsets.allSatisfy({ playlists[position].tracks.indices.contains($0) }) else { throw BiliError.message("歌单条目已变更，请重试。") }
        var next = playlists
        for offset in offsets.sorted(by: >) { next[position].tracks.remove(at: offset) }
        try save(next)
    }

    func moveTracks(in id: UUID, from offsets: IndexSet, to destination: Int) throws {
        let position = try index(id)
        let tracks = playlists[position].tracks
        guard offsets.allSatisfy({ tracks.indices.contains($0) }), (0...tracks.count).contains(destination) else { throw BiliError.message("歌单条目已变更，请重试。") }
        let moving = offsets.map { tracks[$0] }
        var reordered = tracks.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        reordered.insert(contentsOf: moving, at: destination - offsets.filter { $0 < destination }.count)
        var next = playlists
        next[position].tracks = reordered
        try save(next)
    }

    private func index(_ id: UUID) throws -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { throw BiliError.message("这个本机歌单已删除。") }
        return index
    }

    private func save(_ next: [LocalPlaylist]) throws {
        guard error == nil else { throw BiliError.message("本机歌单读取失败，已停止保存以保留原文件。请先修复文件并重试读取。") }
        try validate(next)
        do {
            let data = try JSONEncoder().encode(Snapshot(version: 1, playlists: next))
            guard data.count <= Self.maximumFileSize else { throw BiliError.message("本机歌单资料超过 8 MB，请减少条目或缩短名称。") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch { throw BiliError.message("未能保存本机歌单，改动尚未保存：" + error.localizedDescription) }
        playlists = next
    }

    private func validate(_ playlists: [LocalPlaylist]) throws {
        var ids = Set<UUID>()
        for playlist in playlists {
            guard !playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ids.insert(playlist.id).inserted else { throw BiliError.message("歌单名称或编号无效。") }
            var tracks = Set<String>()
            for track in playlist.tracks {
                guard tracks.insert(track.id).inserted, !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BiliError.message("歌单包含重复或无效的条目。") }
                if let cover = track.cover {
                    guard ["https", "http"].contains(cover.scheme?.lowercased() ?? ""), cover.host != nil, cover.user == nil, cover.password == nil else { throw BiliError.message("歌单封面地址无效。") }
                }
                switch track {
                case .bilibili(let video):
                    guard video.aid > 0, video.bvid.hasPrefix("BV"), video.bvid.count > 2,
                          video.bvid.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }), video.duration >= 0 else { throw BiliError.message("歌单中的 B 站视频资料无效。") }
                case .netEase(let song):
                    guard song.id > 0, song.duration.isFinite, song.duration >= 0 else { throw BiliError.message("歌单中的网易云歌曲资料无效。") }
                }
            }
        }
    }
}
