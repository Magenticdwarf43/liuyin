import AVFoundation
import Foundation
import XCTest
@testable import BiliCore

@MainActor
final class RadioSourceTests: XCTestCase {
    func testRadioAllowsAudioAndMetadataButRejectsVideoOrMissingAudio() throws {
        XCTAssertNoThrow(try NativeRadioSource.validate(mediaTypes: [.audio, .metadata]))
        XCTAssertThrowsError(try NativeRadioSource.validate(mediaTypes: [.audio, .video]))
        XCTAssertThrowsError(try NativeRadioSource.validate(mediaTypes: [.metadata]))
        XCTAssertThrowsError(try NativeRadioSource.validate(mediaTypes: []))
    }

    func testRadioRejectsCredentialsAndNonNetworkURLs() async throws {
        for url in [URL(string: "https://user:secret@example.com/live")!, URL(fileURLWithPath: "/tmp/radio.aac"), URL(string: "ftp://example.com/live")!] {
            do {
                _ = try await NativeRadioSource.prepare(url: url)
                XCTFail("Invalid radio address must be rejected")
            } catch {}
        }
    }

    func testPreparedNativeAudioItemIsPausedAndCanMoveToPlaybackEngine() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.silentWAV().write(to: url)
        let item = try await NativeRadioSource.prepare(asset: AVURLAsset(url: url))
        XCTAssertEqual(item.currentTime().seconds, 0, accuracy: 0.01)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.asset.cancelLoading() }
        player.play()
        for _ in 0..<40 {
            if player.currentTime().seconds > 0.25 || item.status == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25)
        XCTAssertTrue(item.tracks.contains { $0.assetTrack?.mediaType == .audio })
    }

    func testCancelledPreparationDoesNotReturnAnItem() async throws {
        let task = Task { try await NativeRadioSource.prepare(url: URL(string: "https://example.com/live")!) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled preparation must not install an item")
        } catch is CancellationError {} catch { XCTFail("Expected cancellation, received \(error)") }
    }

    func testSimulatorRadioLiveAACAdvancesDespiteMissingAssetTracks() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_RADIO_LIVE_TESTS"] == "1" else {
            throw XCTSkip("需显式启用真实电台测试")
        }
        let item = try await NativeRadioSource.prepare(url: URL(string: "https://simulatorradio.stream/stream")!)
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            item.asset.cancelLoading()
        }
        defer { deadline.cancel() }
        let assetAudio = try await item.asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(assetAudio.isEmpty, "The extensionless live AAC regression needs item-track validation")
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.asset.cancelLoading() }
        player.play()
        for _ in 0..<100 {
            if player.currentTime().seconds > 0.25 || item.status == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25, "Prepared live AAC must actually advance")
        XCTAssertTrue(item.tracks.contains { $0.assetTrack?.mediaType == .audio })
        XCTAssertFalse(item.tracks.contains { $0.assetTrack?.mediaType == .video })
    }

    private static func silentWAV() -> Data {
        let sampleRate: UInt32 = 44_100
        let pcmSize = sampleRate * 2 * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(pcmSize + 36); data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(Data("data".utf8)); append(pcmSize)
        data.append(Data(repeating: 0, count: Int(pcmSize)))
        return data
    }
}
