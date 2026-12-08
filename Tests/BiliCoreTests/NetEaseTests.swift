import Foundation
import XCTest
@testable import BiliCore

final class NetEaseTests: XCTestCase {
    func testPlaybackIdentifiesTheWebClientWhileRetainingAccountEntitlements() async throws {
        let client = client { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            XCTAssertTrue(cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.contains("os=pc"))
            XCTAssertTrue(cookie.contains("MUSIC_U=fixture"))
            XCTAssertFalse(cookie.contains("SESSDATA"))
            return (200, [:], Data(#"{"code":200,"data":[{"id":42,"code":200,"url":"https://m801.music.126.net/fixture.mp3","br":320000,"time":120000,"freeTrialInfo":null}]}"#.utf8))
        }
        await client.updateCookies(["MUSIC_U": "fixture", "SESSDATA": "must-not-leak"])
        let stream = try await client.playback(for:42)
        XCTAssertFalse(stream.isPreview)
        XCTAssertEqual(stream.bitrate,320000)
    }

    func testSearchParsesCloudSearchArtworkAndKeepsRequestsAnonymous() async throws {
        let client = client { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "music.163.com")
            XCTAssertEqual(request.url?.path, "/api/cloudsearch/pc")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertFalse(request.value(forHTTPHeaderField: "Referer")?.contains("bilibili") == true)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "s" }?.value, "ARIAA 剪刀石头布")
            XCTAssertEqual(query.first { $0.name == "type" }?.value, "1")
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "20")
            return (200, [:], Data(#"{"code":200,"result":{"songs":[{"id":3374934807,"name":"剪刀石头布","dt":182075,"ar":[{"name":"ARIAA"},{"name":"另一位"}],"al":{"name":"单曲","picUrl":"http://p1.music.126.net/cover.jpg","pic":109951172095671211}}]}}"#.utf8))
        }
        let songs = try await client.search("  ARIAA 剪刀石头布  ")
        XCTAssertEqual(songs.count, 1)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.id, 3374934807)
        XCTAssertEqual(song.title, "剪刀石头布")
        XCTAssertEqual(song.artist, "ARIAA / 另一位")
        XCTAssertEqual(song.album, "单曲")
        XCTAssertEqual(song.duration, 182.075, accuracy: 0.001)
        XCTAssertEqual(song.cover?.absoluteString, "https://p1.music.126.net/cover.jpg")
        XCTAssertEqual(song.webURL.absoluteString, "https://music.163.com/#/song?id=3374934807")
    }

    func testSearchStillAcceptsLegacyWebMetadataShape() async throws {
        let client = client { _ in
            (200, [:], Data(#"{"code":200,"result":{"songs":[{"id":42,"name":"Legacy fixture","duration":12345,"artists":[{"name":"Legacy artist"}],"album":{"name":"Legacy album","picUrl":"http://p1.music.126.net/legacy.jpg"}}]}}"#.utf8))
        }
        let songs = try await client.search("fixture")
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.artist, "Legacy artist")
        XCTAssertEqual(song.album, "Legacy album")
        XCTAssertEqual(song.duration, 12.345, accuracy: 0.001)
        XCTAssertEqual(song.cover?.absoluteString, "https://p1.music.126.net/legacy.jpg")
    }

    func testMediaURLPolicyCanProtectEveryPlaybackRedirect() {
        for address in ["https://music.126.net/track.mp3", "https://m801.music.126.net:443/track.mp3?token=fixture", "https://music.163.com/track.mp3", "https://audio.music.163.com/track.mp3"] {
            XCTAssertTrue(NetEaseClient.permitsMediaURL(URL(string: address)!), address)
        }
        for address in ["http://m801.music.126.net/track.mp3", "https://m801.music.126.net:80/track.mp3", "https://m801.music.126.net:444/track.mp3", "https://user:secret@m801.music.126.net/track.mp3", "https://@m801.music.126.net/track.mp3", "https://m801.music.126.net/track.mp3#fragment", "https://music.126.net.evil.example/track.mp3", "https://evil-music.126.net/track.mp3", "https://other.example/track.mp3", "file:///tmp/track.mp3", "track.mp3"] {
            XCTAssertFalse(NetEaseClient.permitsMediaURL(URL(string: address)!), address)
        }
    }

    func testPlaybackUpgradesOfficialCDNAndMarksPreview() async throws {
        let client = client { request in
            XCTAssertEqual(request.url?.path, "/api/song/enhance/player/url")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "ids" }?.value, "[42]")
            return (200, [:], Data(#"{"code":200,"data":[{"id":42,"code":200,"url":"http://m701.music.126.net/fixture.mp3?token=fixture","br":320000,"time":182075,"freeTrialInfo":{"start":30,"end":60}}]}"#.utf8))
        }
        let playback = try await client.playback(for: 42)
        XCTAssertEqual(playback.url.scheme, "https")
        XCTAssertEqual(playback.url.host, "m701.music.126.net")
        XCTAssertEqual(playback.bitrate, 320000)
        XCTAssertTrue(playback.isPreview)
        XCTAssertEqual(playback.duration, 30, accuracy: 0.001)
    }

    func testLyricsReadsTimedTextTranslationAndInstrumentalFlag() async throws {
        let client = client { request in
            XCTAssertEqual(request.url?.path, "/api/song/lyric")
            return (200, [:], Data(#"{"code":200,"lrc":{"lyric":"[00:01]fixture"},"tlyric":{"lyric":"[00:01]测试"},"nolyric":false}"#.utf8))
        }
        let lyrics = try await client.lyrics(for: 42)
        XCTAssertEqual(lyrics.text, "[00:01]fixture")
        XCTAssertEqual(lyrics.translation, "[00:01]测试")
        XCTAssertFalse(lyrics.instrumental)
    }

    func testEmptySearchDoesNotRequestNetwork() async throws {
        let client = client { _ in XCTFail("Blank search must not request the service"); return (200, [:], Data()) }
        let songs = try await client.search(" \n ")
        XCTAssertTrue(songs.isEmpty)
    }

    func testSearchDropsMalformedSongsDuplicatesAndUntrustedCovers() async throws {
        let client = client { _ in
            (200, [:], Data(#"{"code":200,"result":{"songs":[{"id":42,"name":"Valid","duration":1200,"artists":[{"name":"Artist"}],"album":{"name":"Album","picUrl":"https://evil.example/cover.jpg"}},{"id":42,"name":"Duplicate","duration":1200},{"id":-1,"name":"Invalid","duration":1200},{"id":3,"name":" ","duration":1200},{"id":4,"name":"Invalid duration","duration":-1}]}}"#.utf8))
        }
        let songs = try await client.search("fixture")
        XCTAssertEqual(songs.map(\.id), [42])
        XCTAssertNil(songs[0].cover)
    }

    func testUnavailableSongsFailWithoutExposingResponseBody() async {
        for body in [#"{"code":200,"data":[{"id":42,"code":404,"url":null}]}"#, #"{"code":-110,"message":"private-provider-detail"}"#] {
            let client = client { _ in (200, [:], Data(body.utf8)) }
            do { _ = try await client.playback(for: 42); XCTFail("Unavailable media must fail") }
            catch {
                XCTAssertTrue(error.localizedDescription.contains("播放"))
                XCTAssertFalse(error.localizedDescription.contains("private-provider-detail"))
            }
        }
    }

    func testPlaybackRejectsUntrustedURLsAndMismatchedSongIDs() async {
        let urls = ["https://music.126.net.evil.example/song.mp3", "https://evil-music.126.net/song.mp3", "https://evil.example/song.mp3", "https://user:secret@m701.music.126.net/song.mp3", "file:///tmp/song.mp3", "https://m701.music.126.net:444/song.mp3", "https://m701.music.126.net/song.mp3#fragment"]
        for url in urls {
            let client = client { _ in
                let body: [String: Any] = ["code": 200, "data": [["id": 42, "code": 200, "url": url, "br": 320000, "time": 1000]]]
                return (200, [:], try! JSONSerialization.data(withJSONObject: body))
            }
            do { _ = try await client.playback(for: 42); XCTFail("Unsafe media URL must fail: \(url)") }
            catch { XCTAssertFalse(error.localizedDescription.contains("secret")) }
        }
        let mismatched = client { _ in (200, [:], Data(#"{"code":200,"data":[{"id":7,"code":200,"url":"https://m701.music.126.net/song.mp3","time":1000,"br":320000}]}"#.utf8)) }
        do { _ = try await mismatched.playback(for: 42); XCTFail("Never substitute another song") } catch { }
    }

    func testFullPlaybackKeepsActualTimeAndDoesNotInventPreview() async throws {
        let client = client { _ in (200, [:], Data(#"{"code":200,"data":[{"id":42,"code":200,"url":"https://m701.music.126.net/song.mp3","br":320002,"time":182075,"freeTrialInfo":null}]}"#.utf8)) }
        let playback = try await client.playback(for: 42)
        XCTAssertFalse(playback.isPreview)
        XCTAssertEqual(playback.duration, 182.075, accuracy: 0.001)
    }

    func testMissingLyricsAndInstrumentalSongsHaveNoInventedText() async throws {
        for (body, instrumental) in [(#"{"code":200,"lrc":{"lyric":" \n"},"tlyric":{"lyric":""}}"#, false), (#"{"code":200,"nolyric":true}"#, true), (#"{"code":200,"uncollected":true}"#, false)] {
            let client = client { _ in (200, [:], Data(body.utf8)) }
            let lyrics = try await client.lyrics(for: 42)
            XCTAssertNil(lyrics.text)
            XCTAssertNil(lyrics.translation)
            XCTAssertEqual(lyrics.instrumental, instrumental)
        }
    }

    func testRateLimitUsesRetryAfterWithoutLeakingBody() async {
        let client = client { _ in (429, ["Retry-After": "12"], Data("private-response".utf8)) }
        do { _ = try await client.search("fixture"); XCTFail("Rate limit must fail") }
        catch {
            XCTAssertTrue(error.localizedDescription.contains("12"))
            XCTAssertTrue(error.localizedDescription.contains("重试"))
            XCTAssertFalse(error.localizedDescription.contains("private-response"))
        }
    }

    func testOversizedJSONAndMalformedSuccessAreRejected() async {
        var oversized = Data(#"{"code":200,"result":{"songs":[]},"padding":""#.utf8)
        oversized.append(Data(repeating: 32, count: 4 * 1024 * 1024))
        oversized.append(Data(#""}"#.utf8))
        for body in [oversized, Data("<html>not json</html>".utf8), Data(#"{"code":200}"#.utf8)] {
            let client = client { _ in (200, [:], body) }
            do { _ = try await client.search("fixture"); XCTFail("Invalid or excessive service data must fail") } catch { }
        }
    }

    func testCancellationPropagatesWithoutBecomingAServiceError() async {
        let started = expectation(description: "NetEase request started")
        let release = DispatchSemaphore(value: 0)
        let client = client { _ in
            started.fulfill()
            _ = release.wait(timeout: .now() + 2)
            return (200, [:], Data(#"{"code":200,"result":{"songs":[]}}"#.utf8))
        }
        let request = Task { try await client.search("fixture") }
        await fulfillment(of: [started], timeout: 2)
        request.cancel()
        release.signal()
        do { _ = try await request.value; XCTFail("Cancelled request must fail") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testRedirectsStayOnOfficialAPIAndNeverForwardCredentials() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let origin = URL(string: "https://music.163.com/api/cloudsearch/pc?s=fixture")!
        let task = session.dataTask(with: origin)
        let response = HTTPURLResponse(url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: [:])!
        let guardDelegate = NetEaseRedirectGuard()
        for address in ["https://music.163.com.evil.example/api/search", "https://other.example/api/search", "http://music.163.com/api/search", "https://music.163.com:444/api/search", "https://user:secret@music.163.com/api/search", "https://m1.music.126.net/api/search"] {
            var redirected = true
            guardDelegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: address)!)) { redirected = $0 != nil }
            XCTAssertFalse(redirected, address)
        }
        var request = URLRequest(url: URL(string: "https://music.163.com:443/api/song/lyric?id=42")!)
        request.setValue("private-cookie", forHTTPHeaderField: "Cookie")
        request.setValue("private-credential", forHTTPHeaderField: "Authorization")
        var allowed: URLRequest?
        guardDelegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) { allowed = $0 }
        XCTAssertNotNil(allowed)
        XCTAssertNil(allowed?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(allowed?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(allowed?.httpShouldHandleCookies, false)
    }

    func testAccountAndPlaybackUseOnlyAllowedNetEaseCookies() async throws {
        let client = client { request in
            let platform = request.url?.path == "/api/song/enhance/player/url" ? "; os=pc" : ""
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "MUSIC_U=fixture-session; __csrf=fixture-csrf" + platform)
            XCTAssertFalse(request.httpShouldHandleCookies)
            if request.url?.path == "/api/nuser/account/get" {
                return (200, [:], Data(#"{"code":200,"account":{"id":42},"profile":{"userId":42,"nickname":"fixture user","vipType":11}}"#.utf8))
            }
            return (200, [:], Data(#"{"code":200,"data":[{"id":42,"code":200,"url":"https://m701.music.126.net/fixture.mp3","br":320000,"time":60000}]}"#.utf8))
        }
        await client.updateCookies(["MUSIC_U": "fixture-session", "__csrf": "fixture-csrf", "SESSDATA": "bili-secret", "MUSIC_A": "anonymous"])
        let account = try await client.account()
        XCTAssertEqual(account.id, 42)
        XCTAssertEqual(account.name, "fixture user")
        _ = try await client.playback(for: 42)
    }

    func testPublicSearchAndLyricsStayAnonymousAfterLogin() async throws {
        let client = client { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return request.url?.path == "/api/song/lyric"
                ? (200, [:], Data(#"{"code":200,"nolyric":true}"#.utf8))
                : (200, [:], Data(#"{"code":200,"result":{"songs":[]}}"#.utf8))
        }
        await client.updateCookies(["MUSIC_U": "fixture-session"])
        _ = try await client.search("fixture")
        _ = try await client.lyrics(for: 42)
    }

    func testCookieValidationAndOfficialLoginScope() throws {
        XCTAssertEqual(NetEaseClient.validCookies(["MUSIC_U": "safe", "__csrf": "bad;injection", "SESSDATA": "private"]), ["MUSIC_U": "safe"])
        XCTAssertTrue(NetEaseClient.validCookies(["MUSIC_U": "bad\r\nCookie: injected"]).isEmpty)
        for address in ["https://music.163.com/#/login", "https://st.music.163.com/login"] {
            XCTAssertTrue(NetEaseClient.permitsLoginURL(URL(string: address)!))
        }
        for address in ["http://music.163.com/login", "https://music.163.com.evil.example/login", "https://163.com/login", "https://u:p@music.163.com/login", "https://music.163.com:444/login"] {
            XCTAssertFalse(NetEaseClient.permitsLoginURL(URL(string: address)!))
        }
        func cookie(_ domain: String, _ value: String) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie(properties: [.domain: domain, .path: "/", .name: "MUSIC_U", .value: value, .secure: "TRUE"]))
        }
        let values = NetEaseClient.loginCookies(from: try [cookie(".music.163.com", "safe"), cookie("music.163.com.evil.example", "evil"), cookie(".163.com", "too-broad")])
        XCTAssertEqual(values, ["MUSIC_U": "safe"])
    }

    func testOfficialSessionCookieWithoutSecureAttributeCanStillBeRead() throws {
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: ".music.163.com", .path: "/", .name: "MUSIC_U", .value: "fixture"]))
        XCTAssertEqual(NetEaseClient.loginCookies(from: [cookie]), ["MUSIC_U": "fixture"])
    }

    func testIncompleteAccountResponseDoesNotExpireSavedSession() async {
        let client = client { _ in (200, [:], Data(#"{"code":200,"account":{"id":42}}"#.utf8)) }
        let expired = expectation(description: "malformed response must not delete login")
        expired.isInverted = true
        await client.updateCookies(["MUSIC_U": "saved"])
        await client.setExpiryHandler { _ in expired.fulfill() }
        do { _ = try await client.account(); XCTFail("Incomplete account must fail") }
        catch { XCTAssertFalse(error is NetEaseAuthenticationError) }
        await fulfillment(of: [expired], timeout: 0.1)
    }

    func testMissingAndExpiredAccountsDoNotBecomeLoggedIn() async {
        for body in [#"{"code":200,"account":null,"profile":null}"#, #"{"code":301}"#] {
            let client = client { _ in (200, [:], Data(body.utf8)) }
            await client.updateCookies(["MUSIC_U": "fixture"])
            do { _ = try await client.account(); XCTFail("Missing account is not a login") }
            catch { XCTAssertTrue(error is NetEaseAuthenticationError) }
        }
    }

    func testAccountResponseFromOldSessionIsDiscarded() async throws {
        let started = expectation(description: "old account request started")
        let release = DispatchSemaphore(value: 0)
        let client = client { _ in
            started.fulfill()
            _ = release.wait(timeout: .now() + 3)
            return (200, [:], Data(#"{"code":200,"account":{"id":42},"profile":{"userId":42,"nickname":"old"}}"#.utf8))
        }
        await client.updateCookies(["MUSIC_U": "old"])
        let response = Task { try await client.account() }
        await fulfillment(of: [started], timeout: 2)
        await client.updateCookies([:])
        release.signal()
        do { _ = try await response.value; XCTFail("Old session result must be discarded") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    private func client(handler: @escaping (URLRequest) -> (Int, [String: String], Data)) -> NetEaseClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetEaseFixtureProtocol.self]
        let identifier = UUID().uuidString
        NetEaseFixtureProtocol.lock.lock()
        NetEaseFixtureProtocol.handlers[identifier] = handler
        NetEaseFixtureProtocol.lock.unlock()
        configuration.httpAdditionalHeaders = ["X-NetEase-Fixture": identifier]
        return NetEaseClient(session: URLSession(configuration: configuration))
    }
}

final class NetEaseFixtureProtocol: URLProtocol {
    static let lock = NSLock()
    static var handlers: [String: (URLRequest) -> (Int, [String: String], Data)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handlers[request.value(forHTTPHeaderField: "X-NetEase-Fixture") ?? ""]
        Self.lock.unlock()
        guard let handler else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        let (status, headers, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers.merging(["Content-Type": "text/plain"]) { original, _ in original })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LiveNetEaseTests: XCTestCase {
    func testPublicSearchPlaybackAndLyricsWithoutLogin() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_LIVE_TESTS"] == "1" else { throw XCTSkip("需显式启用真实网易云公开接口测试") }
        let client = NetEaseClient()
        let songs = try await client.search("ARIAA 剪刀石头布")
        XCTAssertFalse(songs.isEmpty)
        let sample = try XCTUnwrap(songs.first { $0.id == 3374934807 })
        let cover = try XCTUnwrap(sample.cover)
        XCTAssertTrue(NetEaseClient.permitsMediaURL(cover))
        let playback = try await client.playback(for: 3374934807)
        XCTAssertTrue(NetEaseClient.permitsMediaURL(playback.url))
        XCTAssertEqual(playback.url.scheme, "https")
        XCTAssertGreaterThan(playback.bitrate, 0)
        let lyrics = try await client.lyrics(for: 3374934807)
        XCTAssertFalse(lyrics.text?.isEmpty ?? true)
        print("NetEase public check: songs=\(songs.count), covers=\(songs.filter { $0.cover != nil }.count), bitrate=\(playback.bitrate), duration=\(playback.duration), preview=\(playback.isPreview), lyricBytes=\(lyrics.text?.utf8.count ?? 0), translationBytes=\(lyrics.translation?.utf8.count ?? 0)")
        do { _ = try await client.playback(for: 186016); XCTFail("The known unavailable sample must not be substituted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("播放")) }
    }
}
