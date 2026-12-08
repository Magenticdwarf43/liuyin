import XCTest
import Combine
import CryptoKit
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class AppPlaybackTests: XCTestCase {
    func testNetEaseSessionChangeStopsPendingPlaybackAndPreservesTheQueue() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = AudioPlayer(client: BiliClient(), sources: SourceLibrary(directory: directory))
        defer { player.stop() }
        let song = lyricSong()
        player.play(song)
        XCTAssertTrue(player.isLoading)
        player.netEaseSessionChanged()
        let drained = expectation(description: "cancelled transition had a chance to start")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
        XCTAssertNil(player.netEasePlayback)
        XCTAssertEqual(player.queue.items.map(\.id), [PlaybackItem.netEase(song).id])
    }

    func testNewNetEasePlaybackMarksLoadingBeforeItsTaskStarts() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = AudioPlayer(client: BiliClient(), sources: SourceLibrary(directory: directory))
        defer { player.stop() }
        player.play(NetEaseSong(id: 42, title: "fixture", artist: "artist", album: "album", duration: 60, cover: nil))
        XCTAssertTrue(player.isLoading, "未解析音轨前不能让歌词视图按完整歌曲挂载")
        XCTAssertNil(player.netEasePlayback)
    }

    func testNetEaseCacheDoesNotMasqueradeAsLRCLIBWhenNumericIDsOverlap() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data("song".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(key + ".json")
        let cache = #"{"text":"[00:01]fixture","instrumental":false,"label":"fixture artist","sourceID":42,"provider":"netEase","sourceURL":"https://music.163.com/song?id=42"}"#
        try Data(cache.utf8).write(to: file)
        let model = LyricsModel(storageDirectory: directory)
        model.open(trackID: "song", title: "")
        XCTAssertEqual(model.document?.lines.first?.text, "fixture")
        XCTAssertFalse(model.fromLRCLIB)
        XCTAssertEqual(model.sourceName, "网易云音乐")
        XCTAssertEqual(model.sourceURL?.absoluteString, "https://music.163.com/#/song?id=42")
    }

    func testLegacyLyricCachesKeepLRCLIBAndImportedAttribution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data("legacy".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(key + ".json")
        for (sourceID, name) in [("42", "LRCLIB"), ("null", "本地导入")] {
            let cache = "{\"text\":\"[00:01]legacy fixture\",\"instrumental\":false,\"label\":\"legacy\",\"sourceID\":\(sourceID)}"
            try Data(cache.utf8).write(to: file)
            let model = LyricsModel(storageDirectory: directory)
            model.open(trackID: "legacy", title: "")
            XCTAssertEqual(model.sourceName, name)
            XCTAssertEqual(model.document?.lines.first?.text, "legacy fixture")
            XCTAssertEqual(model.fromLRCLIB, sourceID == "42")
            XCTAssertEqual(model.sourceURL?.host, sourceID == "42" ? "lrclib.net" : nil)
        }
    }

    func testLyricCandidateIDsIncludeTheirProvider() throws {
        let lrclib = try JSONDecoder().decode(LyricCandidate.self, from: Data(#"{"id":42,"trackName":"fixture","artistName":"artist","albumName":"album","duration":60,"instrumental":false,"plainLyrics":"fixture","syncedLyrics":null}"#.utf8))
        let song = NetEaseSong(id: 42, title: "fixture", artist: "artist", album: "album", duration: 60, cover: nil)
        XCTAssertNotEqual(LyricsSearchCandidate.lrclib(lrclib).id, LyricsSearchCandidate.netEase(song).id)
    }

    func testExactNetEaseTrackLoadsItsOwnIDAndRestoresTranslationAndSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
        let requested = expectation(description: "exact ID requested without catalog search")
        LyricsRequestsProtocol.configure { request in
            XCTAssertEqual(request.request.url?.path, "/api/song/lyric")
            let query = URLComponents(url: request.request.url!, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first(where: { $0.name == "id" })?.value, "42")
            requested.fulfill()
            request.respond(#"{"code":200,"lrc":{"lyric":"[00:01]Original fixture"},"tlyric":{"lyric":"[00:01]译文测试"},"nolyric":false}"#)
        }
        let model = lyricsModel(directory: directory)
        let loaded = expectation(description: "exact track lyric saved")
        let observation = model.$document.compactMap { $0 }.first().sink { _ in loaded.fulfill() }
        model.open(trackID: "netease:42", title: "fixture", netEaseSong: lyricSong())
        await fulfillment(of: [requested, loaded], timeout: 3)
        observation.cancel()
        XCTAssertEqual(model.document?.lines.first?.text, "Original fixture\n译文测试")
        XCTAssertEqual(model.sourceName, "网易云音乐")
        XCTAssertEqual(model.sourceURL, lyricSong().webURL)
        let restored = LyricsModel(storageDirectory: directory)
        restored.open(trackID: "netease:42", title: "fixture", netEaseSong: lyricSong())
        XCTAssertEqual(restored.document, model.document)
        XCTAssertEqual(restored.sourceURL, lyricSong().webURL)
    }

    func testSlowNetEaseSelectionCannotOverwriteNextTrack() async throws {
        try await assertSlowSelectionIgnored { model in model.open(trackID: "song-B", title: "") }
    }

    func testLyricChoiceCapturedBeforeTrackSwitchCannotStartForNextTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
        LyricsRequestsProtocol.configure { request in
            request.respond(#"{"code":200,"lrc":{"lyric":"[00:01]old choice fixture"},"nolyric":false}"#)
        }
        let model = lyricsModel(directory: directory)
        model.open(trackID: "song-A", title: "")
        model.setProvider(.netEase)
        let oldChoice = LyricsSearchCandidate.netEase(lyricSong())
        model.open(trackID: "song-B", title: "")
        let selected = await model.choose(oldChoice, expectedTrackID: "song-A")
        XCTAssertFalse(selected)
        XCTAssertFalse(model.hasSelection)
        XCTAssertNil(model.document)
    }

    func testNetEaseSearchWaitsForVersionChoiceBeforeLoadingLyrics() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
        LyricsRequestsProtocol.configure { request in
            if request.request.url?.path == "/api/cloudsearch/pc" {
                request.respond(#"{"code":200,"result":{"songs":[{"id":42,"name":"fixture title","duration":61000,"artists":[{"name":"fixture artist"}],"album":{"name":"fixture album"}}]}}"#)
            } else {
                XCTAssertEqual(request.request.url?.path, "/api/song/lyric")
                request.respond(#"{"code":200,"lrc":{"lyric":"[00:01]selected fixture"},"nolyric":false}"#)
            }
        }
        let model = lyricsModel(directory: directory)
        let found = expectation(description: "real-shaped search metadata loaded")
        let observation = model.$candidates.filter { !$0.isEmpty }.first().sink { _ in found.fulfill() }
        model.open(trackID: "video", title: "")
        model.query = "fixture"
        model.search()
        await fulfillment(of: [found], timeout: 3)
        observation.cancel()
        XCTAssertNil(model.document)
        XCTAssertFalse(model.hasSelection)
        let candidate = try XCTUnwrap(model.candidates.first)
        XCTAssertEqual(candidate.title, "fixture title")
        XCTAssertEqual(candidate.artist, "fixture artist")
        XCTAssertEqual(candidate.album, "fixture album")
        XCTAssertEqual(candidate.duration, 61)
        let selected = await model.choose(candidate)
        XCTAssertTrue(selected)
        XCTAssertEqual(model.document?.lines.first?.text, "selected fixture")
    }

    func testNetEaseTranslationOffsetDoesNotRetimeOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
        LyricsRequestsProtocol.configure { request in
            request.respond(#"{"code":200,"lrc":{"lyric":"[offset:1000]\n[00:02]original fixture"},"tlyric":{"lyric":"[offset:500]\n[00:02]translation fixture"},"nolyric":false}"#)
        }
        let model = lyricsModel(directory: directory)
        model.open(trackID: "video", title: "")
        model.setProvider(.netEase)
        let selected = await model.choose(.netEase(lyricSong()))
        XCTAssertTrue(selected)
        XCTAssertEqual(model.document?.lines.map(\.timestamp), [1, 1.5])
        XCTAssertEqual(model.document?.lines.map(\.text), ["original fixture", "translation fixture"])
    }

    func testSlowNetEaseSelectionCannotRestoreRemovedLyrics() async throws {
        try await assertSlowSelectionIgnored(startWithSelection: true) { model in model.removeSelection() }
    }

    func testSlowNetEaseSelectionCannotOverrideAnotherProvider() async throws {
        try await assertSlowSelectionIgnored { model in model.setProvider(.lrclib) }
    }

    func testSlowNetEaseSearchCannotReplaceAnotherTrackOrProvider() async throws {
        for switchTrack in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
            let started = expectation(description: "search request held")
            let stopped = expectation(description: "stale search cancelled")
            var pending: LyricsRequestsProtocol?
            LyricsRequestsProtocol.configure({ request in pending = request; started.fulfill() }, onStop: { stopped.fulfill() })
            let model = lyricsModel(directory: directory)
            model.open(trackID: "song-A", title: "")
            model.setProvider(.netEase)
            model.query = "fixture"
            model.search()
            await fulfillment(of: [started], timeout: 3)
            model.query = ""
            if switchTrack { model.open(trackID: "song-B", title: "") }
            else { model.setProvider(.lrclib) }
            await fulfillment(of: [stopped], timeout: 3)
            pending?.respond(#"{"code":200,"result":{"songs":[{"id":42,"name":"old search","duration":60000,"artists":[{"name":"artist"}],"album":{"name":"album"}}]}}"#)
            XCTAssertTrue(model.candidates.isEmpty)
            XCTAssertFalse(model.isLoading)
            XCTAssertFalse(model.hasSelection)
        }
    }

    private func lyricsModel(directory: URL) -> LyricsModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsRequestsProtocol.self]
        return LyricsModel(storageDirectory: directory, netEaseClient: NetEaseClient(session: URLSession(configuration: configuration)))
    }

    private func lyricSong() -> NetEaseSong {
        NetEaseSong(id: 42, title: "fixture", artist: "fixture artist", album: "fixture album", duration: 60, cover: nil)
    }

    private func assertSlowSelectionIgnored(startWithSelection: Bool = false, _ change: (LyricsModel) -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); LyricsRequestsProtocol.reset() }
        let started = expectation(description: "lyric request held")
        var pending: LyricsRequestsProtocol?
        LyricsRequestsProtocol.configure { request in pending = request; started.fulfill() }
        let model = lyricsModel(directory: directory)
        model.open(trackID: "song-A", title: "")
        if startWithSelection {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let seed = directory.appendingPathComponent("seed.lrc")
            try Data("[00:01]existing fixture".utf8).write(to: seed)
            XCTAssertTrue(model.importFile(seed, expectedTrackID: "song-A"))
            try FileManager.default.removeItem(at: seed)
        }
        model.setProvider(.netEase)
        let selection = Task { await model.choose(.netEase(lyricSong())) }
        await fulfillment(of: [started], timeout: 3)
        change(model)
        pending?.respond(#"{"code":200,"lrc":{"lyric":"[00:01]stale fixture"},"nolyric":false}"#)
        let selected = await selection.value
        XCTAssertFalse(selected)
        XCTAssertFalse(model.hasSelection)
        XCTAssertNil(model.document)
        XCTAssertFalse(model.isSelecting)
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) ?? true)
    }

    func testStaleLyricsImportCannotOverwriteNextSong() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("fixture.lrc")
        try Data("[00:01]测试歌词".utf8).write(to: file)
        let cache = directory.appendingPathComponent("Lyrics")
        let model = LyricsModel(storageDirectory: cache)
        model.open(trackID: "song-A", title: "")
        model.open(trackID: "song-B", title: "")
        XCTAssertFalse(model.importFile(file, expectedTrackID: "song-A"))
        XCTAssertFalse(model.hasSelection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(model.importFile(file, expectedTrackID: "song-B"))
        let restored = LyricsModel(storageDirectory: cache)
        restored.open(trackID: "song-B", title: "")
        XCTAssertEqual(restored.document?.lines.first?.text, "测试歌词")
    }

    func testSourcePersistenceAndFileRemovalPreserveOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("original.wav")
        try Data("fixture audio".utf8).write(to: original)
        let storeDirectory = directory.appendingPathComponent("Sources")
        let library = SourceLibrary(directory: storeDirectory)
        try library.addRadio(name: "测试电台", address: "https://example.com/live.aac")
        await library.importFiles([original])
        XCTAssertNil(library.error)
        let restored = SourceLibrary(directory: storeDirectory)
        XCTAssertEqual(restored.radios.map(\.title), ["测试电台"])
        XCTAssertEqual(restored.files.count, 1)
        let imported = try XCTUnwrap(restored.files.first)
        XCTAssertNotEqual(imported.url, original)
        try restored.removeFile(imported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: imported.url.path))
        XCTAssertEqual(try Data(contentsOf: original), Data("fixture audio".utf8))
        XCTAssertTrue(SourceLibrary(directory: storeDirectory).files.isEmpty)
    }

    func testNetEaseLogoutDoesNotCancelPendingBiliSelection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingPartsProtocol.self]
        let started = expectation(description: "Bili selection resolving parts")
        PendingPartsProtocol.started = { started.fulfill() }
        let player = AudioPlayer(client: BiliClient(session: URLSession(configuration: configuration)), sources: SourceLibrary(directory: directory))
        defer { player.stop(); PendingPartsProtocol.started = nil; PendingPartsProtocol.pending = nil }
        player.play(lyricSong())
        player.play(Video(aid: 1, bvid: "BVfixture", title: "new Bili selection", cover: nil, author: "fixture", duration: 60))
        await fulfillment(of: [started], timeout: 2)
        let selected = expectation(description: "Bili selection survives NetEase logout")
        let observation = player.$queue.dropFirst().first(where: { if case .bilibili = $0.current { return true }; return false }).sink { _ in selected.fulfill() }
        player.netEaseSessionChanged()
        PendingPartsProtocol.pending?.respond()
        await fulfillment(of: [selected], timeout: 1)
        observation.cancel()
        XCTAssertEqual(player.current?.sourceTitle, "B 站")
    }

    func testBiliLogoutPreservesEnqueuedNetEaseSong() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = AudioPlayer(client: BiliClient(), sources: SourceLibrary(directory: directory))
        defer { player.stop() }
        let song = lyricSong()
        let enqueued = expectation(description: "NetEase song queued without resolving playback")
        let observation = player.$queue.dropFirst().first(where: { !$0.items.isEmpty }).sink { _ in enqueued.fulfill() }
        player.enqueue(song)
        await fulfillment(of: [enqueued], timeout: 2)
        observation.cancel()
        player.clearBilibili()
        XCTAssertEqual(player.queue.items.map(\.id), [PlaybackItem.netEase(song).id])
        XCTAssertEqual(player.current?.sourceTitle, "网易云音乐")
    }

    func testLogoutCancelsPendingBiliReplacementWhilePreservingExternalQueue() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = SourceLibrary(directory: directory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingPartsProtocol.self]
        let started = expectation(description: "parts request started")
        PendingPartsProtocol.started = { started.fulfill() }
        let player = AudioPlayer(client: BiliClient(session: URLSession(configuration: configuration)), sources: library)
        defer { player.stop(); PendingPartsProtocol.started = nil; PendingPartsProtocol.pending = nil }
        let external = try ExternalAudio(title: "保留的歌曲", url: URL(fileURLWithPath: "/tmp/fixture.wav"), kind: .file)
        let added = expectation(description: "external item queued")
        let observation = player.$queue.dropFirst().sink { queue in if queue.items.count == 1 { added.fulfill() } }
        player.enqueue(external)
        await fulfillment(of: [added], timeout: 2)
        observation.cancel()
        player.play(Video(aid: 1, bvid: "BVfixture", title: "旧账号的点播", cover: nil, author: "fixture", duration: 60))
        await fulfillment(of: [started], timeout: 2)
        let replaced = expectation(description: "cancelled Bili request must not replace queue")
        replaced.isInverted = true
        let replacementObservation = player.$queue.dropFirst().sink { queue in if case .bilibili = queue.current { replaced.fulfill() } }
        player.clearBilibili()
        PendingPartsProtocol.pending?.respond()
        await fulfillment(of: [replaced], timeout: 0.3)
        replacementObservation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), [PlaybackItem.external(external).id])
        XCTAssertEqual(player.current?.sourceTitle, "本地音频")
    }

    func testBiliLogoutPreservesOrderedNonBiliEnqueuesWaitingForSlowParts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingPartsProtocol.self]
        let started = expectation(description: "Bili enqueue is waiting for parts")
        PendingPartsProtocol.started = { started.fulfill() }
        let player = AudioPlayer(client: BiliClient(session: URLSession(configuration: configuration)), sources: SourceLibrary(directory: directory))
        defer { player.stop(); PendingPartsProtocol.started = nil; PendingPartsProtocol.pending = nil }
        player.enqueue(Video(aid: 1, bvid: "BVfixture", title: "pending Bili song", cover: nil, author: "fixture", duration: 60))
        await fulfillment(of: [started], timeout: 2)
        let song = lyricSong()
        let file = try ExternalAudio(title: "pending local song", url: URL(fileURLWithPath: "/tmp/fixture.wav"), kind: .file)
        player.enqueue(song)
        player.enqueue(file)
        let expected = [PlaybackItem.netEase(song).id, PlaybackItem.external(file).id]
        let preserved = expectation(description: "pending non-Bili songs survive in click order")
        let observation = player.$queue.dropFirst().first(where: { $0.items.map(\.id) == expected }).sink { _ in preserved.fulfill() }
        player.clearBilibili()
        PendingPartsProtocol.pending?.respond()
        await fulfillment(of: [preserved], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), expected)
    }
}

private final class LyricsRequestsProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((LyricsRequestsProtocol) -> Void)?
    private static var onStop: (() -> Void)?
    private let stateLock = NSLock()
    private var cancelled = false
    private var finished = false

    static func configure(_ handler: @escaping (LyricsRequestsProtocol) -> Void, onStop: (() -> Void)? = nil) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler; self.onStop = onStop
    }
    static func reset() { lock.lock(); defer { lock.unlock() }; handler = nil; onStop = nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = Self.handler; Self.lock.unlock()
        handler?(self)
    }
    override func stopLoading() {
        stateLock.lock(); cancelled = true; let wasFinished = finished; stateLock.unlock()
        Self.lock.lock(); let onStop = Self.onStop; Self.lock.unlock()
        if !wasFinished { onStop?() }
    }
    func respond(_ json: String) {
        stateLock.lock()
        guard !cancelled, !finished else { stateLock.unlock(); return }
        finished = true
        stateLock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class PendingPartsProtocol: URLProtocol {
    static var started: (() -> Void)?
    static var pending: PendingPartsProtocol?
    private var cancelled = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard request.url?.path == "/x/web-interface/view" else { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)); return }
        Self.pending = self; Self.started?()
    }
    override func stopLoading() { cancelled = true }
    func respond() {
        guard !cancelled else { return }
        let body = Data(#"{"code":0,"data":{"pages":[{"cid":1,"part":"P1","duration":60}]}}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
