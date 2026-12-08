import XCTest
@testable import BiliCore

final class MediaSourceTests: XCTestCase {
    func testNetEaseMetadataAndQueueIdentityRemainSeparateFromOtherSources() throws {
        let cover = try XCTUnwrap(URL(string: "https://p1.music.126.net/fixture.jpg"))
        let song = NetEaseSong(id: 1, title: "网易云歌曲", artist: "歌手", album: "专辑", duration: 182, cover: cover)
        let netEase = PlaybackItem.netEase(song)
        let video = Video(aid: 1, bvid: "BVtest", title: "B站歌曲", cover: nil, author: "作者", duration: 60)
        let bili = PlaybackItem.bilibili(VideoPart(video: video, cid: 1, title: "P1", duration: 60))
        let file = PlaybackItem.external(try ExternalAudio(title: "本机", url: URL(fileURLWithPath: "/tmp/fixture.wav"), kind: .file))
        XCTAssertEqual(netEase.title, song.title)
        XCTAssertEqual(netEase.artist, song.artist)
        XCTAssertEqual(netEase.cover, cover)
        XCTAssertEqual(netEase.duration, 182)
        XCTAssertEqual(netEase.sourceTitle, "网易云音乐")
        XCTAssertFalse(netEase.isLive)
        XCTAssertNotEqual(netEase.id, bili.id)
        var queue = PlaybackQueue<PlaybackItem>()
        _ = queue.replace([bili, netEase, file])
        XCTAssertEqual(queue.next()?.id, netEase.id)
        XCTAssertEqual(queue.next()?.id, file.id)
        XCTAssertEqual(queue.next()?.id, bili.id)
    }

    func testRadioRejectsCredentialsAndNonNetworkURLs() throws {
        XCTAssertThrowsError(try ExternalAudio(title: "电台", url: XCTUnwrap(URL(string: "https://user:secret@example.com/live")), kind: .radio))
        XCTAssertThrowsError(try ExternalAudio(title: "电台", url: URL(fileURLWithPath: "/tmp/audio.mp3"), kind: .radio))
        let radio = try ExternalAudio(title: "测试电台", url: XCTUnwrap(URL(string: "https://example.com/live.aac")), kind: .radio)
        XCTAssertTrue(PlaybackItem.external(radio).isLive)
    }

    func testMixedQueuePreservesOrderAndLoopsAcrossSources() throws {
        let video = Video(aid: 1, bvid: "BVtest", title: "测试", cover: nil, author: "作者", duration: 60)
        let bili = PlaybackItem.bilibili(VideoPart(video: video, cid: 1, title: "P1", duration: 60))
        let radio = PlaybackItem.external(try ExternalAudio(title: "电台", url: XCTUnwrap(URL(string: "https://example.com/live")), kind: .radio))
        var queue = PlaybackQueue<PlaybackItem>()
        _ = queue.replace([bili, radio])
        XCTAssertEqual(queue.current?.id, bili.id)
        XCTAssertEqual(queue.next(automatic: true)?.id, radio.id)
        XCTAssertEqual(queue.next(automatic: true)?.id, bili.id)
        queue.setMode(.singleLoop)
        XCTAssertEqual(queue.next(automatic: true)?.id, bili.id)
        XCTAssertEqual(queue.next()?.id, radio.id)
    }
}
