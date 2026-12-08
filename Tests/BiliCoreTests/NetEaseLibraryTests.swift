import Foundation
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class NetEaseLibraryTests: XCTestCase {
    func testPendingLocalAdditionClearsOnLogoutSwitchAndSessionRefresh() {
        let model = NetEaseLibraryModel(client: NetEaseClient())
        let first = NetEaseAccount(id: 42, name: "first")
        let song = NetEaseSong(id: 7, title: "private selection", artist: "artist", album: "album", duration: 60, cover: nil)
        for next in [nil, NetEaseAccount(id: 99, name: "second"), first] {
            model.setAccount(first)
            model.localPlaylistCandidate = song
            model.setAccount(next)
            XCTAssertNil(model.localPlaylistCandidate, "Pending additions must not outlive the private-library session")
        }
    }

    func testPlaylistPagesAppendDeduplicateAndStopAtServiceEnd() async {
        var offsets: [String] = []
        let model = NetEaseLibraryModel(client: fixtureClient { request in
            let offset = Self.query(request, "offset")!
            offsets.append(offset)
            return Self.json(["code": 200, "more": offset == "0", "playlist": offset == "0" ? [Self.playlist(7)] : [Self.playlist(7), Self.playlist(8, creator: 99)]])
        })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        await model.loadMorePlaylists()
        await model.loadMorePlaylists()
        await model.loadMorePlaylists()
        XCTAssertEqual(model.playlists.map(\.id), [7, 8])
        XCTAssertEqual(offsets, ["0", "30"])
        XCTAssertFalse(model.hasMorePlaylists)
        XCTAssertNil(model.playlistError)
    }

    func testTrackMetadataLoadsInBoundedBatchesWithoutHidingMissingSongs() async throws {
        let model = NetEaseLibraryModel(client: fixtureClient { request in
            switch request.url?.path {
            case "/api/user/playlist": return Self.json(["code": 200, "more": false, "playlist": [Self.playlist(7, tracks: 102)]])
            case "/api/v6/playlist/detail":
                var playlist = Self.playlist(7, tracks: 102)
                playlist["trackIds"] = (1...102).map { ["id": $0] }
                return Self.json(["code": 200, "playlist": playlist])
            default:
                let ids = Self.query(request, "ids")!
                let firstBatch = ids.hasPrefix("[1,")
                let songs = firstBatch ? (1...100).map(Self.song) : [Self.song(102)]
                return Self.json(["code": 200, "songs": songs])
            }
        })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        await model.loadMorePlaylists()
        await model.select(try XCTUnwrap(model.playlists.first))
        XCTAssertEqual(model.songs.count, 100)
        XCTAssertEqual(model.songs.first?.id, 1)
        XCTAssertEqual(model.songs.last?.id, 100)
        XCTAssertEqual(model.processedTrackCount, 100)
        XCTAssertTrue(model.hasMoreSongs)
        await model.loadMoreSongs()
        XCTAssertEqual(model.songs.count, 101)
        XCTAssertEqual(model.songs.last?.id, 102)
        XCTAssertEqual(model.processedTrackCount, 102)
        XCTAssertEqual(model.unavailableTrackCount, 1)
        XCTAssertFalse(model.hasMoreSongs)
        XCTAssertNil(model.songError)
    }

    func testLogoutClearsCachedLibraryAndCannotRepopulateFromOldRequests() async {
        let started = expectation(description: "old library request started")
        let release = DispatchSemaphore(value: 0)
        let model = accountModel { request in
            if request.url?.path == "/api/nuser/account/get" { return Self.validAccount }
            started.fulfill(); _ = release.wait(timeout: .now() + 3)
            return Self.json(["code": 200, "more": false, "playlist": [Self.playlist(7)]])
        }
        _ = await model.login(["MUSIC_U": "old"], attempt: model.beginLogin())
        let pending = Task { await model.library.loadMorePlaylists() }
        await fulfillment(of: [started], timeout: 2)
        await model.logout()
        release.signal()
        await pending.value
        XCTAssertNil(model.account)
        XCTAssertTrue(model.library.playlists.isEmpty)
        XCTAssertTrue(model.library.songs.isEmpty)
        XCTAssertNil(model.library.selectedPlaylist)
        XCTAssertFalse(model.library.isLoadingPlaylists)
    }

    func testAccountSwitchClearsLoadedPlaylistAndTrackData() async throws {
        let model = accountModel { request in
            switch request.url?.path {
            case "/api/nuser/account/get": return Self.validAccount
            case "/api/user/playlist": return Self.json(["code": 200, "more": false, "playlist": [Self.playlist(7, tracks: 1)]])
            case "/api/v6/playlist/detail":
                var playlist = Self.playlist(7, tracks: 1); playlist["trackIds"] = [["id": 1]]
                return Self.json(["code": 200, "playlist": playlist])
            default: return Self.json(["code": 200, "songs": [Self.song(1)]])
            }
        }
        _ = await model.login(["MUSIC_U": "old"], attempt: model.beginLogin())
        await model.library.loadMorePlaylists()
        await model.library.select(try XCTUnwrap(model.library.playlists.first))
        XCTAssertEqual(model.library.songs.count, 1)
        _ = await model.login(["MUSIC_U": "new"], attempt: model.beginLogin())
        XCTAssertTrue(model.library.playlists.isEmpty)
        XCTAssertTrue(model.library.songs.isEmpty)
        XCTAssertNil(model.library.selectedPlaylist)
        XCTAssertEqual(model.library.processedTrackCount, 0)
    }

    func testSignedOutLibraryDoesNotMakeRequests() async {
        let model = NetEaseLibraryModel(client: fixtureClient { _ in XCTFail("Signed-out library must not request private data"); return "" })
        await model.loadMorePlaylists()
        XCTAssertTrue(model.playlists.isEmpty)
        XCTAssertFalse(model.isLoadingPlaylists)
    }

    func testOldTrackRequestCannotRestoreDetailsAfterAccountChange() async throws {
        let started = expectation(description: "old tracks requested")
        let release = DispatchSemaphore(value: 0)
        let model = NetEaseLibraryModel(client: fixtureClient { request in
            switch request.url?.path {
            case "/api/user/playlist": return Self.json(["code": 200, "more": false, "playlist": [Self.playlist(7, tracks: 1)]])
            case "/api/v6/playlist/detail":
                var playlist = Self.playlist(7, tracks: 1); playlist["trackIds"] = [["id": 1]]
                return Self.json(["code": 200, "playlist": playlist])
            default:
                started.fulfill(); _ = release.wait(timeout: .now() + 3)
                return Self.json(["code": 200, "songs": [Self.song(1)]])
            }
        })
        model.setAccount(NetEaseAccount(id: 42, name: "旧账号"))
        await model.loadMorePlaylists()
        let playlist = try XCTUnwrap(model.playlists.first)
        let pending = Task { await model.select(playlist) }
        await fulfillment(of: [started], timeout: 2)
        model.setAccount(NetEaseAccount(id: 99, name: "新账号"))
        release.signal()
        await pending.value
        XCTAssertEqual(model.accountID, 99)
        XCTAssertNil(model.selectedPlaylist)
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertEqual(model.processedTrackCount, 0)
        XCTAssertFalse(model.isLoadingSongs)
    }

    func testExpiredSessionClearsPreviouslyLoadedPrivateLibrary() async {
        let expired = expectation(description: "account expired")
        var expire = false
        let model = accountModel { request in
            if request.url?.path == "/api/nuser/account/get" { return Self.validAccount }
            if expire { return #"{"code":301}"# }
            return Self.json(["code": 200, "more": false, "playlist": [Self.playlist(7)]])
        }
        _ = await model.login(["MUSIC_U": "fixture"], attempt: model.beginLogin())
        await model.library.loadMorePlaylists()
        XCTAssertEqual(model.library.playlists.count, 1)
        model.onSessionChange = { expired.fulfill() }
        expire = true
        await model.library.refreshPlaylists()
        await fulfillment(of: [expired], timeout: 2)
        XCTAssertNil(model.account)
        XCTAssertTrue(model.library.playlists.isEmpty)
        XCTAssertNil(model.library.accountID)
    }

    private static let validAccount = #"{"code":200,"account":{"id":42},"profile":{"userId":42,"nickname":"用户"}}"#
    private static func playlist(_ id: Int, tracks: Int = 0, creator: Int = 42) -> [String: Any] {
        ["id": id, "name": "歌单 \(id)", "coverImgUrl": "https://p1.music.126.net/cover.jpg", "trackCount": tracks, "creator": ["userId": creator, "nickname": "创建者"]]
    }
    private static func song(_ id: Int) -> [String: Any] {
        ["id": id, "name": "歌曲 \(id)", "duration": 123000, "artists": [["name": "歌手"]], "album": ["name": "专辑", "picUrl": "http://p1.music.126.net/a.jpg"]]
    }
    private static func json(_ object: [String: Any]) -> String { String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! }
    private static func query(_ request: URLRequest, _ name: String) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
    private func accountModel(_ handler: @escaping (URLRequest) -> String) -> NetEaseAccountModel {
        NetEaseAccountModel(makeClient: { self.fixtureClient(handler) }, load: { [:] }, save: { _ in }, clear: {})
    }
    private func fixtureClient(_ handler: @escaping (URLRequest) -> String) -> NetEaseClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetEaseFixtureProtocol.self]
        let identifier = UUID().uuidString
        NetEaseFixtureProtocol.lock.lock()
        NetEaseFixtureProtocol.handlers[identifier] = { (200, [:], Data(handler($0).utf8)) }
        NetEaseFixtureProtocol.lock.unlock()
        configuration.httpAdditionalHeaders = ["X-NetEase-Fixture": identifier]
        return NetEaseClient(session: URLSession(configuration: configuration))
    }
}
