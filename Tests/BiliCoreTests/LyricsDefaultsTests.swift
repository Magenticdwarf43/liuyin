import XCTest
@testable import BiliAudio

@MainActor
final class LyricsDefaultsTests: XCTestCase {
    func testNewTrackDefaultsToNetEaseAfterAnotherTrackUsedLRCLIB() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LyricsModel(storageDirectory: directory)
        model.open(trackID: "first", title: "")
        model.setProvider(.lrclib)
        model.open(trackID: "second", title: "")
        XCTAssertEqual(model.provider, .netEase)
    }

    func testNewPlayerStartsWithNetEaseLyricsSelected() {
        let model = LyricsModel(storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertEqual(model.provider, .netEase)
    }
}
