import XCTest
@testable import BiliCore

final class AudioRangeTests: XCTestCase {
    func testPartialResponseUsesWholeResourceLength() throws {
        let info = try AudioHTTPRange(status: 206, contentRange: "bytes 100-109/1000", contentLength: 10)
        XCTAssertEqual(info.offset, 100)
        XCTAssertEqual(info.totalLength, 1000)
        XCTAssertThrowsError(try AudioHTTPRange(status: 206, contentRange: "bytes 100-109/105", contentLength: 10))
        XCTAssertThrowsError(try AudioHTTPRange(status: 403, contentRange: nil, contentLength: 0))
    }

    func testRangeWindowDiscardsPrefixAndNeverOversends() {
        let chunk = Data("abcdef".utf8)
        XCTAssertEqual(AudioHTTPRange.bytesToSend(chunk, offset: 10, requestedOffset: 12, remaining: 2), Data("cd".utf8))
        XCTAssertEqual(AudioHTTPRange.bytesToSend(chunk, offset: 0, requestedOffset: 100, remaining: 2), Data())
        XCTAssertEqual(AudioHTTPRange.bytesToSend(chunk, offset: 10, requestedOffset: 10, remaining: 100), chunk)
    }
}
