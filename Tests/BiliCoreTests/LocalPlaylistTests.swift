import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class LocalPlaylistTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    func testMixedMetadataSurvivesReloadRenameAndDelete() throws {
        let library = LocalPlaylistLibrary(directory: directory)
        let id = try library.create(name: "  通勤  ", track: .bilibili(video("BVone")))
        XCTAssertTrue(try library.add(.netEase(song(1)), to: id))
        try library.rename(id, name: "日常")
        let restored = LocalPlaylistLibrary(directory: directory)
        XCTAssertNil(restored.error)
        XCTAssertEqual(restored.playlists.first?.name, "日常")
        XCTAssertEqual(restored.playlists.first?.tracks.map(\.id), ["bili:BVone", "netease:1"])
        let bytes = try Data(contentsOf: directory.appendingPathComponent("playlists.json"))
        let text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        XCTAssertFalse(text.contains("cookie"))
        XCTAssertFalse(text.contains("stream"))
        try restored.delete(id)
        XCTAssertTrue(LocalPlaylistLibrary(directory: directory).playlists.isEmpty)
    }

    func testDedupUsesSourceAndIDWhileMoveAndRemovePersistOrder() throws {
        let library = LocalPlaylistLibrary(directory: directory)
        let id = try library.create(name: "混合")
        XCTAssertTrue(try library.add(.bilibili(video("BVone")), to: id))
        XCTAssertTrue(try library.add(.netEase(song(1)), to: id))
        XCTAssertFalse(try library.add(.bilibili(video("BVone", title: "changed")), to: id))
        XCTAssertTrue(try library.add(.bilibili(video("BVtwo")), to: id))
        XCTAssertEqual(library.playlists[0].tracks[0].title, "fixture")
        try library.moveTracks(in: id, from: IndexSet([0, 2]), to: 3)
        XCTAssertEqual(library.playlists[0].tracks.map(\.id), ["netease:1", "bili:BVone", "bili:BVtwo"])
        try library.removeTracks(from: id, at: IndexSet(integer: 1))
        XCTAssertEqual(LocalPlaylistLibrary(directory: directory).playlists[0].tracks.map(\.id), ["netease:1", "bili:BVtwo"])
    }

    func testCorruptFileCannotBeSilentlyOverwrittenAndCanBeRetried() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("playlists.json")
        let original = Data("damaged playlist data".utf8)
        try original.write(to: file)
        let library = LocalPlaylistLibrary(directory: directory)
        XCTAssertNotNil(library.error)
        XCTAssertThrowsError(try library.create(name: "new"))
        XCTAssertEqual(try Data(contentsOf: file), original)
        try FileManager.default.removeItem(at: file)
        library.reload()
        XCTAssertNil(library.error)
        XCTAssertNoThrow(try library.create(name: "new"))
    }

    func testFailedAtomicSaveKeepsPublishedAndStoredPlaylist() throws {
        let library = LocalPlaylistLibrary(directory: directory)
        let id = try library.create(name: "original", track: .netEase(song(1)))
        let file = directory.appendingPathComponent("playlists.json")
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        XCTAssertThrowsError(try library.rename(id, name: "lost change"))
        XCTAssertEqual(library.playlists[0].name, "original")
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testInvalidNamesIndicesAndMetadataCannotChangeSavedData() throws {
        let library = LocalPlaylistLibrary(directory: directory)
        XCTAssertThrowsError(try library.create(name: " \n "))
        let id = try library.create(name: "valid", track: .netEase(song(1)))
        XCTAssertThrowsError(try library.add(.netEase(song(0)), to: id))
        XCTAssertThrowsError(try library.moveTracks(in: id, from: IndexSet(integer: 4), to: 0))
        XCTAssertThrowsError(try library.removeTracks(from: id, at: IndexSet(integer: 3)))
        XCTAssertThrowsError(try library.rename(UUID(), name: "missing"))
        XCTAssertEqual(LocalPlaylistLibrary(directory: directory).playlists[0].tracks.map(\.id), ["netease:1"])
    }

    func testUnsupportedStoredVersionIsProtectedFromOverwrite() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("playlists.json")
        let original = Data(#"{"version":99,"playlists":[]}"#.utf8)
        try original.write(to: file)
        let library = LocalPlaylistLibrary(directory: directory)
        XCTAssertNotNil(library.error)
        XCTAssertThrowsError(try library.create(name: "new"))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testOversizedValidFileIsRejectedAndPreserved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("playlists.json")
        let playlist = LocalPlaylist(name: String(repeating: "x", count: 8 * 1024 * 1024 + 1))
        let original = try JSONEncoder().encode(LocalPlaylistFixtureSnapshot(playlists: [playlist]))
        try original.write(to: file)
        let library = LocalPlaylistLibrary(directory: directory)
        XCTAssertNotNil(library.error)
        XCTAssertThrowsError(try library.create(name: "new"))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testOversizedMutationCannotWriteOrPublishUnboundedData() throws {
        let library = LocalPlaylistLibrary(directory: directory)
        XCTAssertThrowsError(try library.create(name: String(repeating: "x", count: 8 * 1024 * 1024 + 1)))
        XCTAssertTrue(library.playlists.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("playlists.json").path))
    }

    func testThousandEntryMutationAndReloadKeepMetadata() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cover = URL(string: "https://p1.music.126.net/fixture-album-cover.jpg?param=300y300")
        let tracks: [LocalPlaylistTrack] = (1...1_000).map { id in
            id.isMultiple(of: 2)
                ? .netEase(NetEaseSong(id: id, title: "夜航船 · 现场录音 \(id)", artist: "测试歌手", album: "现场专辑", duration: 180, cover: cover))
                : .bilibili(Video(aid: id, bvid: "BVfixture\(id)", title: "夜航船 · 现场录音 \(id)", cover: cover, author: "测试音乐人", duration: 180))
        }
        let playlist = LocalPlaylist(name: "large fixture", tracks: tracks)
        let data = try JSONEncoder().encode(LocalPlaylistFixtureSnapshot(playlists: [playlist]))
        try data.write(to: directory.appendingPathComponent("playlists.json"))
        let readStarted = Date.timeIntervalSinceReferenceDate
        let library = LocalPlaylistLibrary(directory: directory)
        let readMilliseconds = (Date.timeIntervalSinceReferenceDate - readStarted) * 1_000
        let saveStarted = Date.timeIntervalSinceReferenceDate
        try library.rename(playlist.id, name: "renamed")
        let saveMilliseconds = (Date.timeIntervalSinceReferenceDate - saveStarted) * 1_000
        let restored = LocalPlaylistLibrary(directory: directory)
        XCTAssertEqual(restored.playlists.first?.tracks, tracks)
        XCTAssertEqual(restored.playlists.first?.name, "renamed")
        print("Local playlist 1,000-entry persistence: \(data.count) bytes, read \(readMilliseconds) ms, atomic rename \(saveMilliseconds) ms")
    }

    private func video(_ bvid: String, title: String = "fixture") -> Video {
        Video(aid: 1, bvid: bvid, title: title, cover: nil, author: "author", duration: 60)
    }

    private func song(_ id: Int) -> NetEaseSong {
        NetEaseSong(id: id, title: "fixture", artist: "artist", album: "album", duration: 60, cover: nil)
    }
}

private struct LocalPlaylistFixtureSnapshot: Encodable {
    let version = 1
    let playlists: [LocalPlaylist]
}
