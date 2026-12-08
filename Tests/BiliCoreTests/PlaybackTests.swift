import XCTest
import AVFoundation
@testable import BiliCore

final class PlaybackTests: XCTestCase {
    private func part(_ cid: Int) -> VideoPart {
        VideoPart(video: Video(aid: 42, bvid: "BVexample", title: "音乐", cover: nil, author: "演奏者", duration: 180), cid: cid, title: "P\(cid)", duration: 180)
    }

    func testPointPlayReplacesQueueAndPreservesPartOrder() {
        var queue = PlaybackQueue<VideoPart>()
        XCTAssertTrue(queue.replace([part(1), part(2)]))
        XCTAssertEqual(queue.current?.cid, 1)
        XCTAssertEqual(queue.next()?.cid, 2)
        XCTAssertEqual(queue.next()?.cid, 1)
        XCTAssertTrue(queue.replace([part(5)]))
        XCTAssertEqual(queue.items.map(\.cid), [5])
        XCTAssertEqual(queue.current?.cid, 5)
    }

    func testSingleLoopRepeatsAtNaturalEndAndManualNextSkips() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2)])
        queue.setMode(.singleLoop)
        XCTAssertEqual(queue.next(automatic: true)?.cid, 1)
        XCTAssertEqual(queue.next()?.cid, 2)
        XCTAssertEqual(queue.next(automatic: true)?.cid, 2)
        XCTAssertEqual(queue.next()?.cid, 1)
    }

    func testListLoopWrapsAtBothEnds() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2)])
        queue.setMode(.listLoop)
        XCTAssertEqual(queue.previous()?.cid, 2)
        XCTAssertEqual(queue.next(automatic: true)?.cid, 1)
    }

    func testShuffleVisitsEveryItemAndPreviousUsesActualHistory() throws {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(3)])
        queue.setMode(.shuffle)
        var played = [try XCTUnwrap(queue.current).cid]
        for _ in 0..<2 { played.append(try XCTUnwrap(queue.next(automatic: true)).cid) }
        XCTAssertEqual(Set(played), [1, 2, 3])
        XCTAssertEqual(queue.previous()?.cid, played[1])
        XCTAssertEqual(queue.next()?.cid, played[2])
        var last = played[2]
        for _ in 0..<12 {
            let next = try XCTUnwrap(queue.next(automatic: true)).cid
            XCTAssertNotEqual(next, last)
            last = next
        }
    }

    func testClearingQueueKeepsModeAndAppendedItemsCanShuffle() {
        var queue = PlaybackQueue<VideoPart>()
        queue.setMode(.shuffle)
        _ = queue.replace([part(1)])
        queue.clear()
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.mode, .shuffle)
        queue.append([part(2), part(3)])
        XCTAssertEqual(queue.current?.cid, 2)
        XCTAssertEqual(queue.next(automatic: true)?.cid, 3)
    }

    func testEnqueueKeepsCurrentAndRejectsInvalidSelection() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1)])
        queue.append([part(2), part(3)])
        XCTAssertEqual(queue.current?.cid, 1)
        XCTAssertFalse(queue.select(99))
        XCTAssertFalse(queue.replace([]))
        XCTAssertEqual(queue.items.map(\.cid), [1, 2, 3])
        XCTAssertTrue(queue.select(2))
        XCTAssertEqual(queue.previous()?.cid, 2)
    }

    func testRemovingAnotherRowPreservesCurrentDuplicateByPosition() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(2), part(3)])
        _ = queue.select(2)
        XCTAssertTrue(queue.remove(at: 1))
        XCTAssertEqual(queue.items.map(\.cid), [1, 2, 3])
        XCTAssertEqual(queue.index, 1)
        XCTAssertEqual(queue.current?.cid, 2)
        XCTAssertTrue(queue.remove(at: 2))
        XCTAssertEqual(queue.current?.cid, 2)
        XCTAssertEqual(queue.previous()?.cid, 1)
    }

    func testRemovingCurrentAdvancesAndWrapsInListAndSingleLoop() {
        for mode in [PlaybackMode.listLoop, .singleLoop] {
            var queue = PlaybackQueue<VideoPart>()
            _ = queue.replace([part(1), part(2), part(3)])
            queue.setMode(mode)
            _ = queue.select(1)
            XCTAssertTrue(queue.remove(at: 1))
            XCTAssertEqual(queue.current?.cid, 3)
            XCTAssertEqual(queue.index, 1)
            XCTAssertTrue(queue.remove(at: 1))
            XCTAssertEqual(queue.current?.cid, 1)
            XCTAssertEqual(queue.next(automatic: true)?.cid, 1)
        }
    }

    func testRemovingLastRowClearsAndPreservesMode() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1)])
        queue.setMode(.shuffle)
        XCTAssertTrue(queue.remove(at: 0))
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.index, 0)
        XCTAssertEqual(queue.mode, .shuffle)
        XCTAssertNil(queue.next())
        XCTAssertNil(queue.previous())
        XCTAssertFalse(queue.remove(at: 0))
        queue.append([part(2), part(3)])
        XCTAssertEqual(queue.current?.cid, 2)
        XCTAssertEqual(queue.next()?.cid, 3)
    }

    func testRemovingInvalidRowLeavesQueueUnchanged() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2)])
        _ = queue.select(1)
        XCTAssertFalse(queue.remove(at: -1))
        XCTAssertFalse(queue.remove(at: 2))
        XCTAssertEqual(queue.items.map(\.cid), [1, 2])
        XCTAssertEqual(queue.index, 1)
        XCTAssertEqual(queue.next()?.cid, 1)
    }

    func testRemovingCurrentInShuffleKeepsUnplayedItems() throws {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(3), part(4)])
        queue.setMode(.shuffle)
        XCTAssertTrue(queue.remove(at: 0))
        var played = [try XCTUnwrap(queue.current).cid]
        for _ in 0..<2 { played.append(try XCTUnwrap(queue.next()).cid) }
        XCTAssertEqual(Set(played), [2, 3, 4])
        XCTAssertEqual(queue.previous()?.cid, played[1])
        XCTAssertEqual(queue.next()?.cid, played[2])
    }

    func testRemovingAnotherShuffleRowRemapsHistoryAndRemainingItems() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(3), part(4)])
        queue.setMode(.shuffle)
        _ = queue.select(3)
        XCTAssertTrue(queue.remove(at: 1))
        XCTAssertEqual(queue.current?.cid, 4)
        XCTAssertEqual(queue.index, 2)
        XCTAssertEqual(queue.previous()?.cid, 1)
        XCTAssertEqual(queue.next()?.cid, 4)
        XCTAssertEqual(queue.next()?.cid, 3)
    }

    func testRemovingCurrentShuffleRowUsesForwardHistory() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(3), part(4)])
        queue.setMode(.shuffle)
        _ = queue.select(1)
        _ = queue.select(2)
        _ = queue.select(3)
        _ = queue.previous()
        _ = queue.previous()
        XCTAssertEqual(queue.current?.cid, 2)
        XCTAssertTrue(queue.remove(at: 1))
        XCTAssertEqual(queue.current?.cid, 3)
        XCTAssertEqual(queue.next()?.cid, 4)
        XCTAssertEqual(queue.previous()?.cid, 3)
        XCTAssertEqual(queue.previous()?.cid, 1)
    }

    func testRemovingShuffleHistoryRowDoesNotReplayAdjacentSurvivor() {
        var queue = PlaybackQueue<VideoPart>()
        _ = queue.replace([part(1), part(2), part(3), part(4)])
        queue.setMode(.shuffle)
        _ = queue.select(1)
        _ = queue.select(0)
        _ = queue.select(2)
        _ = queue.previous()
        _ = queue.previous()
        _ = queue.previous()
        XCTAssertTrue(queue.remove(at: 1))
        XCTAssertEqual(queue.current?.cid, 1)
        XCTAssertEqual(queue.next()?.cid, 3)
        XCTAssertEqual(queue.next()?.cid, 4)
        XCTAssertEqual(queue.previous()?.cid, 3)
        XCTAssertEqual(queue.previous()?.cid, 1)
    }
}

@MainActor
final class LivePlaybackTests: XCTestCase {
    func testSwitchingAudioQualityPreservesSeekPosition() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_LIVE_TESTS"] == "1" else { throw XCTSkip("需显式启用真实 B 站网络测试") }
        do {
            let client = BiliClient()
            let video = Video(aid: 0, bvid: "BV1GJ411x7h7", title: "公开测试视频", cover: nil, author: "", duration: 0)
            let parts = try await client.parts(for: video)
            let tracks = try await client.tracks(for: XCTUnwrap(parts.first))
            let first = try XCTUnwrap(tracks.first { $0.id == 30280 }).source
            let second = try XCTUnwrap(tracks.first { $0.id == 30232 }).source
            defer { first.cancel(); second.cancel() }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: first.asset))
            player.isMuted = true
            defer { player.pause() }
            let target = CMTime(seconds: 30, preferredTimescale: 600)
            let initialSeek = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            XCTAssertTrue(initialSeek)
            player.replaceCurrentItem(with: AVPlayerItem(asset: second.asset))
            let switchedSeek = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            XCTAssertTrue(switchedSeek)
            XCTAssertEqual(player.currentTime().seconds, 30, accuracy: 0.5)
            player.play()
            for _ in 0..<20 {
                if player.currentTime().seconds > 30.25 { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertGreaterThan(player.currentTime().seconds, 30.25)
        } catch {
            let failure = error as NSError
            XCTFail("音质切换验证失败：\(failure.domain)（\(failure.code)）")
        }
    }

    func testPublicMusicVideoHasPlayableAudio() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_LIVE_TESTS"] == "1" else { throw XCTSkip("需显式启用真实 B 站网络测试") }
        do {
            let client = BiliClient()
            let video = Video(aid: 0, bvid: "BV1v14y1W7Wu", title: "公开音乐视频", cover: nil, author: "", duration: 0)
            let parts = try await client.parts(for: video)
            let tracks = try await client.tracks(for: XCTUnwrap(parts.first))
            let chosen = try XCTUnwrap(QualityPolicy.select(tracks: tracks, preference: .automatic, throughput: nil))
            let source = chosen.source
            defer { source.cancel() }
            let playable = try await source.asset.load(.isPlayable)
            XCTAssertTrue(playable)
        } catch {
            let failure = error as NSError
            let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
            XCTFail("音乐视频点播验证失败：\(failure.domain)（\(failure.code)），底层 \(underlying?.domain ?? "none")（\(underlying?.code ?? 0)）")
        }
    }

    @MainActor
    func testPublicVideoUsesPlayableAudioWithoutVideo() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_LIVE_TESTS"] == "1" else { throw XCTSkip("需显式启用真实 B 站网络测试") }
        do {
        let client = BiliClient()
        let video = Video(aid: 0, bvid: "BV1GJ411x7h7", title: "公开测试视频", cover: nil, author: "", duration: 0)
        let parts = try await client.parts(for: video)
        let tracks = try await client.tracks(for: XCTUnwrap(parts.first))
        let chosen = try XCTUnwrap(QualityPolicy.select(tracks: tracks, preference: .automatic, throughput: nil))
        let source = chosen.source
        defer { source.cancel() }
        let asset = source.asset
        let playable = try await asset.load(.isPlayable)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertTrue(playable)
        XCTAssertFalse(audioTracks.isEmpty)
        XCTAssertTrue(videoTracks.isEmpty)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.isMuted = true
        player.play()
        defer { player.pause() }
        for _ in 0..<20 {
            if player.currentTime().seconds > 0.25 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25)
        } catch {
            let failure = error as NSError
            XCTFail("真实播放验证失败：\(failure.domain)（\(failure.code)）")
        }
    }
}
