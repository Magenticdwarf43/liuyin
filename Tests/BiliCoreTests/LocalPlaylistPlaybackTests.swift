import Combine
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class LocalPlaylistPlaybackTests: XCTestCase {
    func testSelectingMixedPlaylistRowKeepsTheFollowingSongsAndWrapsInOrder() async {
        let player = makePlayer()
        let originalMode = player.playbackMode
        player.choosePlaybackMode(.listLoop)
        defer { player.stop(); player.choosePlaybackMode(originalMode); LocalPlaylistProtocol.reset() }
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { request.respondParts(firstCID: 11) }
        }
        let queued = expectation(description: "selected row and the rest of the collection are queued")
        let observation = player.$queue.first(where: { $0.items.count == 4 }).sink { _ in queued.fulfill() }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))], startingAt: 1)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["bili:BVone-11", "bili:BVone-12", "netease:2", "netease:1"])
        XCTAssertEqual(player.current?.id, "bili:BVone-11")
        player.next(automatic: true)
        XCTAssertEqual(player.current?.id, "bili:BVone-12")
        player.next(automatic: true)
        XCTAssertEqual(player.current?.id, "netease:2")
        XCTAssertTrue(player.wantsPlayback)
    }

    func testPendingRemoteCollectionCannotReplaceANewerSelection() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        var release: CheckedContinuation<[LocalPlaylistTrack], Never>?
        let started = expectation(description: "collection metadata pending")
        player.playPlaylist(startingAt: .netEase(song(1))) {
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        player.play(song(9))
        release?.resume(returning: [.netEase(song(1)), .netEase(song(2))])
        let drained = expectation(description: "old metadata completion drained")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:9"])
        XCTAssertNil(player.error)
    }

    func testRemoteCollectionFindsSelectedSongByIDAndRetainsLaterEnqueues() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        var release: CheckedContinuation<[LocalPlaylistTrack], Never>?
        let started = expectation(description: "metadata pending")
        player.playPlaylist(startingAt: .netEase(song(2))) {
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        player.enqueue(song(9))
        let queued = expectation(description: "collection is followed by the explicit enqueue")
        let observation = player.$queue.first(where: { $0.items.count == 4 }).sink { _ in queued.fulfill() }
        let updated = NetEaseSong(id: 2, title: "updated title", artist: "artist", album: "album", duration: 60, cover: nil)
        release?.resume(returning: [.netEase(song(1)), .netEase(updated), .netEase(song(3))])
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:2", "netease:3", "netease:1", "netease:9"])
        XCTAssertEqual(player.current?.title, "updated title")
    }

    func testNetEaseLogoutCancelsPendingRemoteCollection() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        var release: CheckedContinuation<[LocalPlaylistTrack], Never>?
        let started = expectation(description: "private collection pending")
        player.playPlaylist(startingAt: .netEase(song(1))) {
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        player.netEaseSessionChanged()
        release?.resume(returning: [.netEase(song(1))])
        let drained = expectation(description: "old completion ignored")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertTrue(player.queue.items.isEmpty)
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
    }

    func testBiliLogoutKeepsPendingNetEaseCollectionAndOnlyDiscardsBiliEnqueues() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        var release: CheckedContinuation<[LocalPlaylistTrack], Never>?
        let started = expectation(description: "NetEase collection pending")
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { XCTFail("Logged-out Bili enqueue must not run") }
        }
        player.playPlaylist(startingAt: .netEase(song(1))) {
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        player.enqueue(video("BVone")); player.enqueue(song(9))
        player.clearBilibili()
        let queued = expectation(description: "independent NetEase work survives")
        let observation = player.$queue.first(where: { $0.items.count == 3 }).sink { _ in queued.fulfill() }
        release?.resume(returning: [.netEase(song(1)), .netEase(song(2))])
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1", "netease:2", "netease:9"])
        XCTAssertTrue(player.wantsPlayback)
    }

    func testNetEaseLogoutKeepsIndependentEnqueuesBehindPendingCollection() async throws {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        var release: CheckedContinuation<[LocalPlaylistTrack], Never>?
        let started = expectation(description: "NetEase collection pending")
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { request.respondParts(firstCID: 11) }
        }
        player.playPlaylist(startingAt: .netEase(song(1))) {
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        player.enqueue(video("BVone"))
        player.enqueue(try ExternalAudio(title: "local", url: URL(fileURLWithPath: "/tmp/fixture.wav"), kind: .file))
        player.netEaseSessionChanged()
        let queued = expectation(description: "independent Bili and local enqueues survive")
        let observation = player.$queue.first(where: { $0.items.count == 3 }).sink { _ in queued.fulfill() }
        release?.resume(returning: [.netEase(song(1))])
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.prefix(2).map(\.id), ["bili:BVone-11", "bili:BVone-12"])
        XCTAssertEqual(player.queue.items.last?.title, "local")
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
    }

    func testFirstNetEasePreparationStartsBeforeLaterBiliPartsResolve() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let firstStarted = expectation(description: "first song preparation starts immediately")
        let laterStarted = expectation(description: "later Bili metadata remains pending")
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/api/song/enhance/player/url" { firstStarted.fulfill() }
            if request.request.url?.path == "/x/web-interface/view" { laterStarted.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [firstStarted, laterStarted], timeout: 2)
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1"])
        XCTAssertTrue(player.wantsPlayback)
        XCTAssertTrue(player.isLoading)
    }

    func testLaterBiliFailureKeepsFirstPreparationAndContinuesOrderedTail() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let firstStarted = expectation(description: "first song preparation starts")
        let laterStarted = expectation(description: "later Bili metadata remains pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/api/song/enhance/player/url" { firstStarted.fulfill() }
            if request.request.url?.path == "/x/web-interface/view" { pending = request; laterStarted.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [firstStarted, laterStarted], timeout: 2)
        player.enqueue(song(9))
        let queued = expectation(description: "later song and explicit enqueue follow failed entry")
        let observation = player.$queue.first(where: { $0.items.count == 3 }).sink { _ in queued.fulfill() }
        pending?.respondFailure()
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1", "netease:2", "netease:9"])
        XCTAssertEqual(player.current?.id, "netease:1")
        XCTAssertTrue(player.wantsPlayback)
        XCTAssertTrue(player.isLoading)
        XCTAssertTrue(player.error?.contains("部分") == true)
    }

    func testPlayAllExpandsBiliPartsInMixedOrderAndRetainsPlaybackMode() async {
        let player = makePlayer()
        let originalMode = player.playbackMode
        defer { player.stop(); player.choosePlaybackMode(originalMode); LocalPlaylistProtocol.reset() }
        player.choosePlaybackMode(.singleLoop)
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" {
                let bvid = URLComponents(url: request.request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "bvid" }?.value
                request.respondParts(firstCID: bvid == "BVone" ? 11 : 21)
            }
        }
        let queued = expectation(description: "all mixed entries expanded in playlist order")
        let observation = player.$queue.first(where: { $0.items.count == 6 }).sink { _ in queued.fulfill() }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2)), .bilibili(video("BVtwo"))])
        XCTAssertTrue(player.isLoading)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1", "bili:BVone-11", "bili:BVone-12", "netease:2", "bili:BVtwo-21", "bili:BVtwo-22"])
        XCTAssertEqual(player.playbackMode, .singleLoop)
        XCTAssertTrue(player.wantsPlayback)
    }

    func testLaterEnqueueWaitsForPendingPlaylistReplacement() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "playlist is resolving Bili metadata")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.bilibili(video("BVone")), .netEase(song(1))])
        await fulfillment(of: [started], timeout: 2)
        player.enqueue(song(9))
        let queued = expectation(description: "later enqueue survives replacement")
        let observation = player.$queue.first(where: { $0.items.count == 4 }).sink { _ in queued.fulfill() }
        pending?.respondParts(firstCID: 11)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["bili:BVone-11", "bili:BVone-12", "netease:1", "netease:9"])
    }

    func testBiliLogoutRetainsPlaylistNetEaseEntriesAndLaterEnqueueInOrder() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "playlist Bili resolution pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [started], timeout: 2)
        player.enqueue(song(9))
        player.clearBilibili()
        pending?.respondParts(firstCID: 11)
        let drained = expectation(description: "cancelled playlist has drained")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1", "netease:2", "netease:9"])
    }

    func testNetEaseLogoutDoesNotCancelPendingBiliPlaylistResolution() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "Bili resolution pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.bilibili(video("BVone")), .netEase(song(1))])
        await fulfillment(of: [started], timeout: 2)
        player.netEaseSessionChanged()
        let queued = expectation(description: "Bili playlist resolution is retained")
        let observation = player.$queue.first(where: { $0.items.count == 3 }).sink { _ in queued.fulfill() }
        pending?.respondParts(firstCID: 11)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["bili:BVone-11", "bili:BVone-12", "netease:1"])
    }

    func testNewSelectionCancelsPendingPlaylistWithoutStaleQueueCommit() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "old playlist pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.bilibili(video("BVone")), .netEase(song(1))])
        await fulfillment(of: [started], timeout: 2)
        player.play(song(9))
        pending?.respondParts(firstCID: 11)
        let drained = expectation(description: "cancelled playlist has drained")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:9"])
    }

    func testSwitchingAfterPrefixStartsCancelsTailWithoutStaleError() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "later Bili entry is pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(player.current?.id, "netease:1")
        player.play(song(9))
        pending?.respondFailure()
        let drained = expectation(description: "obsolete expansion drained")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:9"])
        XCTAssertNil(player.error)
    }

    func testRemovingPrefixKeepsPendingPlaylistTailWithoutRestartingPlayback() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "later Bili entry is pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [started], timeout: 2)
        player.removeQueueItem(0)
        let queued = expectation(description: "pending tail survives prefix removal")
        let observation = player.$queue.first(where: { $0.items.count == 3 }).sink { _ in queued.fulfill() }
        pending?.respondParts(firstCID: 11)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["bili:BVone-11", "bili:BVone-12", "netease:2"])
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
    }

    func testNetEaseLogoutPausesPrefixWhileBiliTailFinishesWithoutAutoplay() async {
        let player = makePlayer()
        defer { player.stop(); LocalPlaylistProtocol.reset() }
        let started = expectation(description: "later Bili entry is pending")
        var pending: LocalPlaylistProtocol?
        LocalPlaylistProtocol.configure { request in
            if request.request.url?.path == "/x/web-interface/view" { pending = request; started.fulfill() }
        }
        player.playPlaylist([.netEase(song(1)), .bilibili(video("BVone")), .netEase(song(2))])
        await fulfillment(of: [started], timeout: 2)
        player.netEaseSessionChanged()
        let queued = expectation(description: "independent Bili tail finishes")
        let observation = player.$queue.first(where: { $0.items.count == 4 }).sink { _ in queued.fulfill() }
        pending?.respondParts(firstCID: 11)
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.map(\.id), ["netease:1", "bili:BVone-11", "bili:BVone-12", "netease:2"])
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
    }

    private func makePlayer() -> AudioPlayer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LocalPlaylistProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Local-Playlist-Test": LocalPlaylistProtocol.beginSession()]
        let session = URLSession(configuration: configuration)
        return AudioPlayer(client: BiliClient(session: session), sources: SourceLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), netEaseClient: NetEaseClient(session: session))
    }

    private func song(_ id: Int) -> NetEaseSong {
        NetEaseSong(id: id, title: "fixture", artist: "artist", album: "album", duration: 60, cover: nil)
    }

    private func video(_ bvid: String) -> Video {
        Video(aid: 1, bvid: bvid, title: "fixture", cover: nil, author: "artist", duration: 60)
    }
}

private final class LocalPlaylistProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var sessionID = ""
    private static var handlers: [String: (LocalPlaylistProtocol) -> Void] = [:]
    private let stateLock = NSLock()
    private var cancelled = false

    static func beginSession() -> String { lock.lock(); defer { lock.unlock() }; sessionID = UUID().uuidString; return sessionID }
    static func configure(_ handler: @escaping (LocalPlaylistProtocol) -> Void) { lock.lock(); defer { lock.unlock() }; handlers[sessionID] = handler }
    static func reset() { lock.lock(); defer { lock.unlock() }; handlers.removeAll() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.lock(); let handler = Self.handlers[request.value(forHTTPHeaderField: "X-Local-Playlist-Test") ?? ""]; Self.lock.unlock(); handler?(self) }
    override func stopLoading() { stateLock.lock(); cancelled = true; stateLock.unlock() }

    func respondParts(firstCID: Int) {
        respond("{\"code\":0,\"data\":{\"pages\":[{\"cid\":\(firstCID),\"part\":\"P1\",\"duration\":60},{\"cid\":\(firstCID + 1),\"part\":\"P2\",\"duration\":60}]}}")
    }

    func respondFailure() { respond(#"{"code":-404,"message":"fixture unavailable"}"#) }

    private func respond(_ json: String) {
        stateLock.lock(); let cancelled = cancelled; stateLock.unlock()
        guard !cancelled else { return }
        let data = Data(json.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
