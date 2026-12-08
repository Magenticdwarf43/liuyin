import XCTest
@testable import BiliCore

final class ClientTests: XCTestCase {
    func testPlaybackFolderIncludesAllPagesAndDeduplicatesVideosInOrder() async throws {
        var pages: [String] = []
        let client = client { request in
            let page = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)!.queryItems!.first{$0.name == "pn"}!.value!
            pages.append(page)
            let ids = page == "1" ? [1,2] : [2,3]
            let rows: [[String:Any]] = ids.map { ["id":$0,"bvid":"BV\($0)","title":"song \($0)","type":2,"duration":60,"upper":["name":"artist"]] }
            let body = try! JSONSerialization.data(withJSONObject:["code":0,"data":["medias":rows,"has_more":page == "1"]])
            return (200,String(data:body,encoding:.utf8)!)
        }
        let videos = try await client.allFolderVideos(id:7)
        XCTAssertEqual(videos.map(\.bvid),["BV1","BV2","BV3"])
        XCTAssertEqual(pages,["1","2"])
    }

    func testWBIUsesKnownSignatureAndRemovesReservedCharacters() {
        let result = WBI.sign(parameters: ["foo": "114", "bar": "514", "zab": "1919810"], imageKey: "7cd084941338484aae1ad9425b84077c", subKey: "4932caff0ff746eab6f01bf08b70ac45", timestamp: 1702204169)
        XCTAssertEqual(result["w_rid"], "8f6f2b5b3d485fe1886cec6a0be8c5d4")
        let sanitized = WBI.sign(parameters: ["keyword": "a!'()* b"], imageKey: "7cd084941338484aae1ad9425b84077c", subKey: "4932caff0ff746eab6f01bf08b70ac45", timestamp: 1702204169)
        XCTAssertEqual(sanitized["keyword"], "a b")
    }

    func testWBIQueryUsesPercentEncodedSpacesAndUnicode() {
        XCTAssertEqual(WBI.query(["keyword": "五一四 one"]), "keyword=%E4%BA%94%E4%B8%80%E5%9B%9B%20one")
    }

    func testSearchParsesHighlightedTitlesAndPagination() async throws {
        let client = client { request in
            if request.url!.path.hasSuffix("/nav") { return (200, Self.nav) }
            XCTAssertEqual(request.url?.host, "api.bilibili.com")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "keyword" }?.value, "piano")
            XCTAssertNotNil(query.first { $0.name == "w_rid" }?.value)
            return (200, #"{"code":0,"data":{"numResults":22,"result":[{"aid":42,"bvid":"BVexample","title":"<em class=\"keyword\">Piano</em> &amp; Violin","pic":"//i0.hdslb.com/cover.jpg","author":"演奏者","duration":"3:05"}]}}"#)
        }
        let page = try await client.search("piano", page: 1)
        XCTAssertEqual(page.videos.first?.title, "Piano & Violin")
        XCTAssertEqual(page.videos.first?.duration, 185)
        XCTAssertEqual(page.videos.first?.cover?.scheme, "https")
        XCTAssertTrue(page.hasMore)
    }

    func testExpiredAccountIsNotReportedAsLoggedIn() async {
        let client = client { _ in (200, #"{"code":-101,"message":"账号未登录"}"#) }
        do { _ = try await client.account(); XCTFail("Expired login must fail") }
        catch {
            guard case BiliError.sessionExpired = error else { return XCTFail("Expired account needs a recognizable session error") }
        }
    }

    func testHTTP412HasActionableErrorWithoutResponseBodyOrURL() async {
        let client = client { _ in (412, "private server response") }
        do { _ = try await client.account(); XCTFail("HTTP 412 must fail") }
        catch {
            XCTAssertTrue(error.localizedDescription.contains("412"))
            XCTAssertFalse(error.localizedDescription.contains("private server response"))
            XCTAssertFalse(error.localizedDescription.contains("https://"))
        }
    }

    func testFavoriteWriteRequiresCSRFBeforeNetworkRequest() async {
        let client = client { _ in XCTFail("Missing CSRF must prevent write"); return (200, #"{"code":0}"#) }
        do { try await client.setFavorites(aid: 42, add: [100], remove: []); XCTFail("Write must require login") }
        catch { XCTAssertTrue(error.localizedDescription.contains("登录")) }
    }

    func testResponseFromOldSessionCannotRestoreAccountAfterLogout() async {
        let started = expectation(description: "old account request started")
        let release = DispatchSemaphore(value: 0)
        let client = client { _ in
            started.fulfill()
            _ = release.wait(timeout: .now() + 3)
            return (200, #"{"code":0,"data":{"isLogin":true,"mid":42,"uname":"old account"}}"#)
        }
        await client.updateCookies(["SESSDATA": "old"])
        let response = Task { try await client.account() }
        await fulfillment(of: [started], timeout: 2)
        await client.updateCookies([:])
        release.signal()
        do { _ = try await response.value; XCTFail("Old session result must be discarded") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    private func client(handler: @escaping (URLRequest) -> (Int, String)) -> BiliClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let identifier = UUID().uuidString
        FixtureProtocol.lock.lock()
        FixtureProtocol.handlers[identifier] = handler
        FixtureProtocol.lock.unlock()
        configuration.httpAdditionalHeaders = ["X-Test-Fixture": identifier]
        return BiliClient(session: URLSession(configuration: configuration))
    }

    private static let nav = #"{"code":-101,"data":{"isLogin":false,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}"#
}

private final class FixtureProtocol: URLProtocol {
    static let lock = NSLock()
    static var handlers: [String: (URLRequest) -> (Int, String)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let identifier = request.value(forHTTPHeaderField: "X-Test-Fixture") ?? ""
        let handler = Self.handlers[identifier]
        Self.lock.unlock()
        guard let handler else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        let (status, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
