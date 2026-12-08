import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class NetEaseSearchTests: XCTestCase {
    func testReturningToSearchReusesOnlyTheSameQueryAndScope() async {
        let model = makeModel()
        SearchResponseProtocol.set(#"{"code":200,"result":{"albums":[{"id":7,"name":"Old","size":1}]}}"#)
        model.search("old", scope: .albums)
        await waitForSearch(model)
        SearchResponseProtocol.set(#"{"code":200,"result":{"albums":[{"id":8,"name":"New","size":2}]}}"#)
        model.searchIfNeeded("new", scope: .albums)
        await waitForSearch(model)
        XCTAssertEqual(model.albums.map(\.id), [8])
        SearchResponseProtocol.set(#"{"code":500}"#)
        model.searchIfNeeded(" new ", scope: .albums)
        XCTAssertFalse(model.isSearching)
        XCTAssertEqual(model.albums.map(\.id), [8])
        XCTAssertNil(model.error)
        SearchResponseProtocol.set(#"{"code":200,"result":{"songs":[{"id":123,"name":"New","dt":1000}]}}"#)
        model.searchIfNeeded("new", scope: .songs)
        await waitForSearch(model)
        XCTAssertEqual(model.songs.map(\.id), [123])
        XCTAssertTrue(model.albums.isEmpty)
    }

    func testAlbumSearchPublishesAlbumsAndChangingScopeClearsTheOtherResults() async {
        SearchResponseProtocol.set(#"{"code":200,"result":{"albums":[{"id":7,"name":"Album","size":2,"artist":{"name":"Artist"},"publishTime":1276012800000}]}}"#)
        let model = makeModel()
        model.search("album", scope: .albums)
        await waitForSearch(model)
        XCTAssertEqual(model.albums.map(\.id), [7])
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.isEmpty)
        SearchResponseProtocol.set(#"{"code":200,"result":{"songs":[{"id":123,"name":"Fixture","duration":180000}]}}"#)
        model.search("song", scope: .songs)
        XCTAssertTrue(model.albums.isEmpty)
        await waitForSearch(model)
        XCTAssertEqual(model.songs.map(\.id), [123])
        model.search(" ", scope: .albums)
        XCTAssertTrue(model.isEmpty)
        XCTAssertFalse(model.didSearch)
    }

    func testSearchPublishesCatalogAndEmptyQueryClearsIt() async throws {
        SearchResponseProtocol.set(#"{"code":200,"result":{"songs":[{"id":123,"name":"Fixture","duration":180000,"artists":[{"name":"Artist"}],"album":{"name":"Album"}}]}}"#)
        let model = makeModel()
        model.search(" Fixture ")
        await waitForSearch(model)
        XCTAssertEqual(model.songs.map(\.id), [123])
        XCTAssertTrue(model.didSearch)
        XCTAssertNil(model.error)
        model.search(" \n ")
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.didSearch)
        XCTAssertFalse(model.isSearching)
    }

    func testServiceErrorStopsLoadingAndKeepsResultsEmpty() async {
        SearchResponseProtocol.set(#"{"code":429}"#)
        let model = makeModel()
        model.search("Fixture")
        await waitForSearch(model)
        XCTAssertTrue(model.songs.isEmpty)
        XCTAssertFalse(model.isSearching)
        XCTAssertTrue(model.error?.contains("频繁") == true)
        model.cancel()
        XCTAssertFalse(model.isSearching)
    }

    private func makeModel() -> NetEaseSearchModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SearchResponseProtocol.self]
        return NetEaseSearchModel(client: NetEaseClient(session: URLSession(configuration: configuration)))
    }

    private func waitForSearch(_ model: NetEaseSearchModel) async {
        for _ in 0..<100 {
            if !model.isSearching { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("搜索应在本地响应后结束")
    }
}

private final class SearchResponseProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var body = Data()
    static func set(_ text: String) { lock.withLock { body = Data(text.utf8) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Self.lock.withLock { Self.body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
