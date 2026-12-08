import Foundation
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class NetEaseRecommendationTests: XCTestCase {
    func testDailySongsUseCurrentNetEaseSessionAndPreserveOrderAndMetadata() async throws {
        let client = fixtureClient { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "music.163.com")
            XCTAssertEqual(request.url?.path, "/api/v3/discovery/recommend/songs")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "MUSIC_U=fixture; __csrf=csrf")
            XCTAssertFalse(request.httpShouldHandleCookies)
            return Self.response([3, 1, 3])
        }
        await client.updateCookies(["MUSIC_U": "fixture", "__csrf": "csrf", "SESSDATA": "must-not-leak"])
        let songs = try await client.recommendedSongs()
        XCTAssertEqual(songs.map(\.id), [3, 1])
        XCTAssertEqual(songs[0].title, "歌曲 3")
        XCTAssertEqual(songs[0].artist, "歌手 / 合作者")
        XCTAssertEqual(songs[0].album, "专辑")
        XCTAssertEqual(songs[0].duration, 123.456, accuracy: 0.001)
        XCTAssertEqual(songs[0].cover?.absoluteString, "https://p1.music.126.net/cover.jpg")
    }

    func testMalformedDailyRecommendationsFailInsteadOfBecomingAnEmptySuccess() async {
        for body in [
            #"{"code":200}"#,
            #"{"code":200,"data":{"dailySongs":"invalid"}}"#,
            #"{"code":200,"data":{"dailySongs":[{"id":-1,"name":"bad","dt":1000}]}}"#,
            #"{"code":200,"data":{"dailySongs":[{"id":1,"name":"bad","dt":-1}]}}"#,
            Self.response(Array(1...101))
        ] {
            let client = fixtureClient { _ in body }
            do { _ = try await client.recommendedSongs(); XCTFail("Malformed recommendations must be reported") }
            catch { XCTAssertTrue(error is BiliError) }
        }
    }

    func testEmptyRecommendationResponseIsACompletedLoad() async {
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in Self.response([]) })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        await model.refresh()
        XCTAssertTrue(model.didLoad)
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.error)
    }

    func testHomeReusesTodaysRecommendationsAndReloadsOnTheNextDay() async {
        var calls = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
            calls += 1
            return Self.response([calls])
        }, now: { now })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        await model.loadIfNeeded()
        await model.loadIfNeeded()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(model.songs.map(\.id), [1])
        now = now.addingTimeInterval(86_400)
        await model.loadIfNeeded()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.songs.map(\.id), [2])
    }

    func testFailedRefreshPreservesSameSessionSongsAndOffersRetry() async {
        var fail = false
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
            fail ? #"{"code":500}"# : Self.response([7])
        })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        await model.refresh()
        fail = true
        await model.refresh()
        XCTAssertEqual(model.songs.map(\.id), [7])
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.isLoading)
        fail = false
        await model.refresh()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.songs.map(\.id), [7])
    }

    func testSignedOutHomeDoesNotRequestPrivateRecommendations() async {
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
            XCTFail("Signed-out home must offer login without requesting private recommendations")
            return ""
        })
        await model.refresh()
        await model.loadIfNeeded()
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.didLoad)
    }

    func testLogoutAccountSwitchAndSessionRefreshDiscardPendingResponses() async {
        let first = NetEaseAccount(id: 42, name: "旧账号")
        for next in [nil, NetEaseAccount(id: 99, name: "新账号"), first] {
            let started = expectation(description: "recommendations requested")
            let release = DispatchSemaphore(value: 0)
            let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
                started.fulfill()
                _ = release.wait(timeout: .now() + 3)
                return Self.response([7])
            })
            model.setAccount(first)
            let oldSession = model.sessionID
            let pending = Task { await model.loadIfNeeded() }
            await fulfillment(of: [started], timeout: 2)
            model.setAccount(next)
            release.signal()
            await pending.value
            XCTAssertNotEqual(model.sessionID, oldSession)
            XCTAssertEqual(model.accountID, next?.id)
            XCTAssertTrue(model.songs.isEmpty)
            XCTAssertFalse(model.didLoad)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.error)
        }
    }

    func testCancelledRecommendationRequestDoesNotPublishResultsOrErrors() async {
        let started = expectation(description: "recommendations requested")
        let release = DispatchSemaphore(value: 0)
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
            started.fulfill()
            _ = release.wait(timeout: .now() + 3)
            return Self.response([7])
        })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        let pending = Task { await model.refresh() }
        await fulfillment(of: [started], timeout: 2)
        pending.cancel()
        release.signal()
        await pending.value
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.didLoad)
        XCTAssertNil(model.error)
    }

    func testClosingTheFirstHomeConsumerDoesNotStrandAnotherWindow() async {
        let started = expectation(description: "shared home load started")
        let secondEntered = expectation(description: "second home joined")
        let release = DispatchSemaphore(value: 0)
        var calls = 0
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in
            calls += 1
            started.fulfill()
            _ = release.wait(timeout: .now() + 3)
            return Self.response([7])
        })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        let first = Task { await model.loadIfNeeded() }
        await fulfillment(of: [started], timeout: 2)
        let second = Task { secondEntered.fulfill(); await model.loadIfNeeded() }
        await fulfillment(of: [secondEntered], timeout: 2)
        first.cancel()
        release.signal()
        await first.value
        await second.value
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(model.songs.map(\.id), [7])
        XCTAssertTrue(model.didLoad)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.error)
    }

    func testAlreadyCancelledRefreshDoesNotBlockTheCurrentSessionRequest() async {
        let model = NetEaseRecommendationsModel(client: fixtureClient { _ in Self.response([7]) })
        model.setAccount(NetEaseAccount(id: 42, name: "用户"))
        let cancelled = Task { await model.refresh() }
        cancelled.cancel()
        let current = Task { await model.refresh() }
        await cancelled.value
        await current.value
        XCTAssertEqual(model.songs.map(\.id), [7])
        XCTAssertTrue(model.didLoad)
        XCTAssertFalse(model.isLoading)
    }

    func testAccountOwnerClearsLoadedRecommendationsOnLoginSwitchAndLogout() async {
        let account = accountModel { request in
            if request.url?.path == "/api/nuser/account/get" {
                return Self.accountResponse(request.value(forHTTPHeaderField: "Cookie")?.contains("new") == true ? 99 : 42)
            }
            return Self.response([7])
        }
        let first = await account.login(["MUSIC_U": "old"], attempt: account.beginLogin())
        XCTAssertTrue(first)
        await account.recommendations.refresh()
        XCTAssertEqual(account.recommendations.songs.map(\.id), [7])
        let oldSession = account.recommendations.sessionID
        let second = await account.login(["MUSIC_U": "new"], attempt: account.beginLogin())
        XCTAssertTrue(second)
        XCTAssertEqual(account.recommendations.accountID, 99)
        XCTAssertNotEqual(account.recommendations.sessionID, oldSession)
        XCTAssertTrue(account.recommendations.songs.isEmpty)
        await account.recommendations.refresh()
        await account.logout()
        XCTAssertNil(account.recommendations.accountID)
        XCTAssertTrue(account.recommendations.songs.isEmpty)
    }

    func testRestoreMakesRecommendationsAvailableAndExpiryClearsThem() async {
        var expired = false
        let account = accountModel { request in
            if request.url?.path == "/api/nuser/account/get" { return Self.accountResponse(42) }
            return expired ? #"{"code":301}"# : Self.response([7])
        }
        await account.restoreSession()
        XCTAssertEqual(account.recommendations.accountID, 42)
        await account.recommendations.refresh()
        XCTAssertEqual(account.recommendations.songs.map(\.id), [7])
        let cleared = expectation(description: "expired account cleared")
        account.onSessionChange = { cleared.fulfill() }
        expired = true
        await account.recommendations.refresh()
        await fulfillment(of: [cleared], timeout: 2)
        XCTAssertNil(account.account)
        XCTAssertNil(account.recommendations.accountID)
        XCTAssertTrue(account.recommendations.songs.isEmpty)
    }

    private static func response(_ ids: [Int]) -> String {
        let songs: [[String: Any]] = ids.map {
            ["id": $0, "name": "歌曲 \($0)", "dt": 123456,
             "ar": [["name": "歌手"], ["name": "合作者"]],
             "al": ["name": "专辑", "picUrl": "http://p1.music.126.net/cover.jpg"]]
        }
        return String(data: try! JSONSerialization.data(withJSONObject: ["code": 200, "data": ["dailySongs": songs]]), encoding: .utf8)!
    }

    private static func accountResponse(_ id: Int) -> String {
        #"{"code":200,"account":{"id":\#(id)},"profile":{"userId":\#(id),"nickname":"用户"}}"#
    }

    private func accountModel(_ handler: @escaping (URLRequest) -> String) -> NetEaseAccountModel {
        NetEaseAccountModel(makeClient: { self.fixtureClient(handler) }, load: { ["MUSIC_U": "saved"] }, save: { _ in }, clear: {})
    }

    private func fixtureClient(_ handler: @escaping (URLRequest) -> String) -> NetEaseClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetEaseFixtureProtocol.self]
        let id = UUID().uuidString
        NetEaseFixtureProtocol.lock.lock()
        NetEaseFixtureProtocol.handlers[id] = { (200, [:], Data(handler($0).utf8)) }
        NetEaseFixtureProtocol.lock.unlock()
        configuration.httpAdditionalHeaders = ["X-NetEase-Fixture": id]
        return NetEaseClient(session: URLSession(configuration: configuration))
    }
}

final class LiveNetEaseRecommendationTests: XCTestCase {
    func testOfficialDailyRecommendationResponseWithoutUserCredentials() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_LIVE_TESTS"] == "1" else {
            throw XCTSkip("需显式启用真实网易云公开接口测试")
        }
        let songs = try await NetEaseClient().recommendedSongs()
        XCTAssertLessThanOrEqual(songs.count, 100)
        XCTAssertEqual(Set(songs.map(\.id)).count, songs.count)
        XCTAssertTrue(songs.allSatisfy { $0.id > 0 && !$0.title.isEmpty && $0.duration >= 0 })
        print("NetEase daily endpoint response: songs=\(songs.count); no user credentials used")
    }
}
