import XCTest
@testable import BiliCore

final class QualityTests: XCTestCase {
    private let low = AudioTrack(id: 30216, url: URL(string: "https://audio.bilivideo.com/low.m4s")!, bandwidth: 64000, codec: "mp4a.40.5")
    private let mid = AudioTrack(id: 30232, url: URL(string: "https://audio.bilivideo.com/mid.m4s")!, bandwidth: 132000, codec: "mp4a.40.2")
    private let high = AudioTrack(id: 30280, url: URL(string: "https://audio.bilivideo.com/high.m4s")!, bandwidth: 192000, codec: "mp4a.40.2")

    func testParsingUsesOnlyAudioAndRejectsInsecureStreams() throws {
        let dash: [String: Any] = [
            "video": [["id": 80, "baseUrl": "https://cdn.example/video.m4s", "bandwidth": 9000000]],
            "audio": [
                ["id": 30280, "baseUrl": "https://cdn.example/audio.m4s", "bandwidth": 203786, "codecs": "mp4a.40.2"],
                ["id": 30216, "baseUrl": "http://cdn.example/insecure.m4s", "bandwidth": 64000]
            ],
            "flac": ["audio": NSNull()], "dolby": ["audio": NSNull()]
        ]
        let result = try AudioTrack.parse(dash: dash)
        XCTAssertEqual(result.map(\.id), [30280])
        XCTAssertEqual(result.first?.bandwidth, 203786)
        XCTAssertThrowsError(try AudioTrack.parse(dash: ["video": []]))
    }

    func testAutomaticChoosesBestSustainableAudioWithHeadroom() {
        XCTAssertEqual(QualityPolicy.select(tracks: [high, low, mid], preference: .automatic, throughput: 250000)?.id, 30232)
        XCTAssertEqual(QualityPolicy.select(tracks: [high, low, mid], preference: .automatic, throughput: 500000)?.id, 30280)
        XCTAssertEqual(QualityPolicy.select(tracks: [high, low, mid], preference: .automatic, throughput: 10000)?.id, 30216)
    }

    func testManualDoesNotChangeWithNetworkSpeed() {
        XCTAssertEqual(QualityPolicy.select(tracks: [high, low, mid], preference: .manual(30280), throughput: 1000)?.id, 30280)
        XCTAssertEqual(QualityPolicy.select(tracks: [high, low], preference: .manual(30232), throughput: nil)?.id, 30216)
        XCTAssertNil(QualityPolicy.select(tracks: [high], preference: .manual(30216), throughput: nil))
    }

    func testLosslessRequiresBandwidthEvidenceAndFallsBackWhenAbsent() {
        let flac = AudioTrack(id: 30251, url: high.url, bandwidth: 1800000, codec: "fLaC")
        XCTAssertEqual(QualityPolicy.select(tracks: [high, flac], preference: .automatic, throughput: nil)?.id, 30280)
        XCTAssertEqual(QualityPolicy.select(tracks: [high, flac], preference: .automatic, throughput: 5000000)?.id, 30251)
        XCTAssertEqual(QualityPolicy.select(tracks: [low, high], preference: .manual(30251), throughput: nil)?.id, 30280)
    }

    func testAdaptiveDownshiftsOnStallButDoesNotOscillate() {
        var policy = AdaptiveQualityPolicy()
        XCTAssertEqual(policy.recommend(tracks: [low, mid, high], current: high, buffered: 0, throughput: 150000, stalled: true, now: 100)?.id, 30216)
        XCTAssertNil(policy.recommend(tracks: [low, mid, high], current: low, buffered: 25, throughput: 900000, stalled: false, now: 105))
        XCTAssertEqual(policy.recommend(tracks: [low, mid, high], current: low, buffered: 25, throughput: 900000, stalled: false, now: 145)?.id, 30280)
    }
}
