import Foundation
import XCTest
@testable import BiliCore

final class NetEasePlaylistTests: XCTestCase {
    func testPlaybackCollectionIncludesTracksBeyondFirstPageInOrder() async throws {
        var batches: [Int] = []
        let client = fixtureClient { request in
            if request.url?.path == "/api/v6/playlist/detail" {
                let ids = (1...102).map { ["id": $0] }
                let playlist: [String:Any] = ["id":7,"name":"fixture","trackCount":102,"creator":["userId":42],"trackIds":ids]
                return String(data: try! JSONSerialization.data(withJSONObject:["code":200,"playlist":playlist]),encoding:.utf8)!
            }
            let query = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)!.queryItems!
            let ids = try! JSONDecoder().decode([Int].self,from:Data(query.first{$0.name == "ids"}!.value!.utf8))
            batches.append(ids.count)
            let songs: [[String:Any]] = ids.reversed().map { ["id":$0,"name":"song \($0)","dt":1000] }
            return String(data:try! JSONSerialization.data(withJSONObject:["code":200,"songs":songs]),encoding:.utf8)!
        }
        let songs = try await client.playlistSongs(id:7)
        XCTAssertEqual(songs.map(\.id),Array(1...102))
        XCTAssertEqual(batches,[100,2])
    }

    func testUserPlaylistsKeepRealMetadataAndPaginationAndOnlySendNetEaseCookies() async throws {
        let client = fixtureClient { request in
            XCTAssertEqual(request.url?.path, "/api/user/playlist")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "MUSIC_U=fixture")
            XCTAssertFalse(request.httpShouldHandleCookies)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "uid" }?.value, "42")
            XCTAssertEqual(query.first { $0.name == "offset" }?.value, "30")
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "30")
            return #"{"code":200,"more":true,"playlist":[{"id":7,"name":"我的收藏","coverImgUrl":"http://p1.music.126.net/cover.jpg","trackCount":234,"creator":{"userId":99,"nickname":"创建者"},"subscribed":true}]}"#
        }
        await client.updateCookies(["MUSIC_U": "fixture", "SESSDATA": "must-not-leak"])
        let page = try await client.playlists(userID: 42, offset: 30)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.nextOffset, 60)
        let playlist = try XCTUnwrap(page.playlists.first)
        XCTAssertEqual(playlist.id, 7)
        XCTAssertEqual(playlist.title, "我的收藏")
        XCTAssertEqual(playlist.cover?.absoluteString, "https://p1.music.126.net/cover.jpg")
        XCTAssertEqual(playlist.trackCount, 234)
        XCTAssertEqual(playlist.creatorID, 99)
        XCTAssertEqual(playlist.creatorName, "创建者")
    }

    func testPlaylistReadsCompleteIDsInsteadOfTruncatedEmbeddedTracks() async throws {
        let client = fixtureClient { request in
            XCTAssertEqual(request.url?.path, "/api/v6/playlist/detail")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "n" }?.value, "0")
            return #"{"code":200,"playlist":{"id":7,"name":"完整歌单","trackCount":3,"coverImgUrl":"https://other.example/untrusted.jpg","creator":{"userId":42,"nickname":"用户"},"trackIds":[{"id":3},{"id":1},{"id":2}],"tracks":[{"id":3,"name":"only embedded track"}]}}"#
        }
        let detail = try await client.playlist(id: 7)
        XCTAssertEqual(detail.trackIDs, [3, 1, 2])
        XCTAssertEqual(detail.playlist.trackCount, 3)
        XCTAssertNil(detail.playlist.cover)
    }

    func testFirstPageCanIncludeLikedMusicWithoutSkippingNextPaginationSlot() async throws {
        let client = fixtureClient { _ in
            let rows: [[String: Any]] = (1...31).map { ["id": $0, "name": "歌单 \($0)", "trackCount": 0, "creator": ["userId": 42]] }
            return String(data: try! JSONSerialization.data(withJSONObject: ["code": 200, "more": true, "playlist": rows]), encoding: .utf8)!
        }
        let page = try await client.playlists(userID: 42)
        XCTAssertEqual(page.playlists.count, 31)
        XCTAssertEqual(page.nextOffset, 30)
        XCTAssertTrue(page.hasMore)
    }

    func testSongBatchesRestorePlaylistOrderAndReportMissingIDsThroughReturnedCount() async throws {
        let client = fixtureClient { request in
            XCTAssertEqual(request.url?.path, "/api/song/detail")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "ids" }?.value, "[3,1,2]")
            return #"{"code":200,"songs":[{"id":1,"name":"第一首","duration":1200,"artists":[{"name":"歌手"}],"album":{"name":"专辑","picUrl":"http://p1.music.126.net/a.jpg"}},{"id":3,"name":"第三首","dt":3000,"ar":[{"name":"另一位"}],"al":{"name":"另一张"}}]}"#
        }
        let songs = try await client.songs(ids: [3, 1, 2])
        XCTAssertEqual(songs.map(\.id), [3, 1])
        XCTAssertEqual(songs[0].artist, "另一位")
        XCTAssertEqual(songs[1].duration, 1.2, accuracy: 0.001)
        XCTAssertEqual(songs[1].cover?.scheme, "https")
    }

    func testMalformedOrIncompletePlaylistResponsesFailInsteadOfPretendingToBeComplete() async {
        for body in [
            #"{"code":200,"more":true,"playlist":[]}"#,
            #"{"code":200,"playlist":[{"id":7,"name":"bad","trackCount":-1}]}"#,
            #"{"code":200,"playlist":{"id":7,"name":"incomplete","trackCount":2,"trackIds":[{"id":1}]}}"#,
            #"{"code":200,"playlist":{"id":8,"name":"wrong playlist","trackCount":0,"trackIds":[]}}"#
        ] {
            let client = fixtureClient { _ in body }
            do {
                if body.contains("more") || body.contains("-1") { _ = try await client.playlists(userID: 42) }
                else { _ = try await client.playlist(id: 7) }
                XCTFail("Incomplete or mismatched playlist data must fail")
            } catch { }
        }
    }

    func testInvalidIDsAndExcessiveBatchesNeverReachNetwork() async {
        let client = fixtureClient { _ in XCTFail("Invalid input must fail before requesting"); return "" }
        for ids in [[-1], Array(1...101), [1, 1]] {
            do { _ = try await client.songs(ids: ids); XCTFail("Invalid batch must fail") } catch { }
        }
        do { _ = try await client.playlists(userID: 0); XCTFail("Invalid user must fail") } catch { }
        do { _ = try await client.playlists(userID: 1, offset: -1); XCTFail("Invalid offset must fail") } catch { }
        do { _ = try await client.playlist(id: 0); XCTFail("Invalid playlist must fail") } catch { }
    }

    func testAccountSwitchDiscardsAnOldPrivatePlaylistResponse() async {
        let started = expectation(description: "playlist requested")
        let release = DispatchSemaphore(value: 0)
        let client = fixtureClient { _ in
            started.fulfill(); _ = release.wait(timeout: .now() + 3)
            return #"{"code":200,"more":false,"playlist":[]}"#
        }
        await client.updateCookies(["MUSIC_U": "old"])
        let pending = Task { try await client.playlists(userID: 42) }
        await fulfillment(of: [started], timeout: 2)
        await client.updateCookies(["MUSIC_U": "new"])
        release.signal()
        do { _ = try await pending.value; XCTFail("Old private response must be discarded") }
        catch { XCTAssertTrue(error is CancellationError) }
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

final class LiveNetEasePlaylistTests: XCTestCase {
    func testPublicPlaylistMetadataIDsAndSmallSongBatchWithoutLogin() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_PLAYLIST_LIVE_TESTS"] == "1" else { throw XCTSkip("需显式启用真实网易云公开歌单测试") }
        let client = NetEaseClient()
        let page = try await client.playlists(userID: 1)
        XCTAssertFalse(page.playlists.isEmpty)
        XCTAssertLessThanOrEqual(page.playlists.count, 31)
        let detail = try await client.playlist(id: 3778678)
        XCTAssertEqual(detail.playlist.title, "热歌榜")
        XCTAssertEqual(detail.trackIDs.count, detail.playlist.trackCount)
        XCTAssertGreaterThan(detail.trackIDs.count, 100)
        let songs = try await client.songs(ids: Array(detail.trackIDs.prefix(3)))
        XCTAssertFalse(songs.isEmpty)
        XCTAssertTrue(songs.allSatisfy { !$0.title.isEmpty })
        print("NetEase public playlist check: playlists=\(page.playlists.count), more=\(page.hasMore), tracks=\(detail.trackIDs.count), sampleSongs=\(songs.count)")
    }
}
