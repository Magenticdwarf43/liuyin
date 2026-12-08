import AVFoundation
import Combine
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class QueueRemovalTests: XCTestCase {
    func testRemovingAnotherRowKeepsCurrentLoadAndPlaybackIntent() async {
        let player = makePlayer()
        defer { player.stop() }
        await loadTwo(player)
        player.removeQueueItem(1)
        XCTAssertEqual(player.current?.id, "netease:1")
        XCTAssertEqual(player.queue.items.count, 1)
        XCTAssertTrue(player.wantsPlayback)
        XCTAssertTrue(player.isLoading)
    }

    func testRemovingCurrentAdvancesAndRemovingLastStopsWithoutStaleReload() async {
        let player = makePlayer()
        defer { player.stop() }
        await loadTwo(player)
        player.removeQueueItem(0)
        XCTAssertEqual(player.current?.id, "netease:2")
        player.removeQueueItem(0)
        let drained = expectation(description: "cancelled transition drained")
        Task { @MainActor in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertNil(player.current)
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isLoading)
    }

    func testRemovingLastRowPreservesAlreadyRequestedPendingEnqueue() async {
        let player = makePlayer()
        defer { player.stop(); PendingQueueRequest.pending = nil; PendingQueueRequest.started = nil }
        player.play(song(1))
        let started = expectation(description: "Bili enqueue awaiting metadata")
        PendingQueueRequest.started = { started.fulfill() }
        player.enqueue(Video(aid: 1, bvid: "BVfixture", title: "pending", cover: nil, author: "fixture", duration: 60))
        await fulfillment(of: [started], timeout: 2)
        player.removeQueueItem(0)
        let appended = expectation(description: "pending queue operation survives deletion")
        let observation = player.$queue.dropFirst().first(where: { if case .bilibili = $0.current { return true }; return false }).sink { _ in appended.fulfill() }
        PendingQueueRequest.pending?.respondParts()
        await fulfillment(of: [appended], timeout: 2)
        observation.cancel()
        XCTAssertEqual(player.queue.items.count, 1)
        XCTAssertFalse(player.wantsPlayback)
    }

    private func loadTwo(_ player: AudioPlayer) async {
        let queued = expectation(description: "two distinct rows queued")
        let observation = player.$queue.dropFirst().first(where: { $0.items.count == 2 }).sink { _ in queued.fulfill() }
        player.play(song(1)); player.enqueue(song(2))
        await fulfillment(of: [queued], timeout: 2)
        observation.cancel()
    }

    private func song(_ id: Int) -> NetEaseSong {
        NetEaseSong(id: id, title: "fixture \(id)", artist: "fixture", album: "fixture", duration: 60, cover: nil)
    }

    private func makePlayer() -> AudioPlayer {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingQueueRequest.self]
        let session = URLSession(configuration: config)
        return AudioPlayer(client: BiliClient(session: session), sources: SourceLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), netEaseClient: NetEaseClient(session: session))
    }
}

private final class PendingQueueRequest: URLProtocol {
    static var started: (() -> Void)?
    static var pending: PendingQueueRequest?
    private var cancelled = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/x/web-interface/view" { Self.pending = self; Self.started?() }
    }
    override func stopLoading() { cancelled = true }
    func respondParts() {
        guard !cancelled else { return }
        let body = Data(#"{"code":0,"data":{"pages":[{"cid":1,"part":"P1","duration":60}]}}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
