import Foundation
import XCTest
@testable import BiliCore
@testable import BiliAudio

final class NetEaseAlbumTests: XCTestCase {
    func testAlbumSearchUsesTheOfficialAlbumTypeWithoutAccountCookies() async throws {
        let client = fixtureClient { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(request.url?.path, "/api/cloudsearch/pc")
            XCTAssertEqual(query.first { $0.name == "type" }?.value, "10")
            XCTAssertEqual(query.first { $0.name == "s" }?.value, "Album")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return #"{"code":200,"result":{"albums":[{"id":7,"name":"Album","size":2,"publishTime":1276012800000,"picUrl":"http://p1.music.126.net/cover.jpg","artists":[{"name":"A"},{"name":"B"}]}]}}"#
        }
        await client.updateCookies(["MUSIC_U": "private"])
        let albums = try await client.searchAlbums(" Album ")
        XCTAssertEqual(albums.map(\.id), [7])
        XCTAssertEqual(albums.first?.artist, "A / B")
        XCTAssertEqual(albums.first?.trackCount, 2)
        XCTAssertEqual(albums.first?.cover?.absoluteString, "https://p1.music.126.net/cover.jpg")
        XCTAssertNotNil(albums.first?.releaseDate)
    }

    func testAlbumDetailRetainsOrderedSongsAndRejectsUnsafeCover() async throws {
        let client = fixtureClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/album/7")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return Self.detail
        }
        let detail = try await client.album(id: 7)
        XCTAssertEqual(detail.album.id, 7)
        XCTAssertEqual(detail.album.artist, "Artist")
        XCTAssertNil(detail.album.cover)
        XCTAssertEqual(detail.songs.map(\.id), [3, 1])
        XCTAssertEqual(detail.songs.map(\.title), ["Third", "First"])
    }

    func testMalformedMismatchedOrIncompleteAlbumDoesNotPretendToBeACompleteAlbum() async {
        for body in [Self.detail.replacingOccurrences(of: "\"size\":2", with: "\"size\":3"),
                     Self.detail.replacingOccurrences(of: "\"id\":7", with: "\"id\":8"),
                     Self.detail.replacingOccurrences(of: "\"dt\":3000", with: "\"dt\":-1"),
                     #"{"code":200,"album":{"id":7,"name":"Album","size":2},"songs":"bad"}"#] {
            let client = fixtureClient { _ in body }
            do { _ = try await client.album(id: 7); XCTFail("Invalid or truncated album must fail") }
            catch { XCTAssertTrue(error is BiliError) }
        }
    }

    func testInvalidAlbumIDAndBlankSearchNeverReachTheNetwork() async throws {
        let client = fixtureClient { _ in XCTFail("Invalid input must not request"); return "" }
        let results = try await client.searchAlbums(" \n ")
        XCTAssertTrue(results.isEmpty)
        do { _ = try await client.album(id: 0); XCTFail("Invalid ID must fail") } catch { }
    }

    func testLiveAlbumSearchAndCompleteTrackListing() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_LIVE_TESTS"] == "1" else {
            throw XCTSkip("需显式启用真实网易云专辑测试")
        }
        let client = NetEaseClient()
        let albums = try await client.searchAlbums("Nicheシンドローム")
        let album = try XCTUnwrap(albums.first { $0.id == 78624 })
        XCTAssertEqual(album.trackCount, 13)
        XCTAssertTrue(album.artist.contains("ONE OK ROCK"))
        let detail = try await client.album(id: album.id)
        XCTAssertEqual(detail.songs.count, 13)
        XCTAssertEqual(Set(detail.songs.map(\.id)).count, 13)
        XCTAssertTrue(detail.songs.contains { $0.title == "完全感覚Dreamer" })
    }

    @MainActor
    func testCanceledAlbumLoadDoesNotPublishOrLeaveLoadingStuck() async {
        let model = NetEaseAlbumModel(client: fixtureClient { _ in Self.detail })
        let task = Task { await model.load(id: 7) }
        task.cancel()
        await task.value
        XCTAssertNil(model.detail)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.error)
    }

    private static let detail = #"{"code":200,"album":{"id":7,"name":"Album","size":2,"artist":{"name":"Artist"},"picUrl":"https://untrusted.example/cover.jpg"},"songs":[{"id":3,"name":"Third","dt":3000},{"id":1,"name":"First","dt":1000}]}"#

    private func fixtureClient(_ handler: @escaping (URLRequest) -> String) -> NetEaseClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetEaseFixtureProtocol.self]
        let id = UUID().uuidString
        NetEaseFixtureProtocol.lock.withLock { NetEaseFixtureProtocol.handlers[id] = { (200, [:], Data(handler($0).utf8)) } }
        configuration.httpAdditionalHeaders = ["X-NetEase-Fixture": id]
        return NetEaseClient(session: URLSession(configuration: configuration))
    }
}
