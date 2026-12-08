import AVFoundation
import Foundation
import Network
import Combine
import Observation
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class NativeSourceTests: XCTestCase {
    func testNaturalEndMovesFromBiliToNetEaseAndBackWithActualAudio() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_LIVE_TESTS"] == "1",
              ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_LIVE_TESTS"] == "1" else {
            throw XCTSkip("需显式启用真实双平台播放测试")
        }
        let engine = AVPlayer(); engine.isMuted = true
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let player = AudioPlayer(client:BiliClient(), sources:SourceLibrary(directory:directory), engine:engine)
        let originalMode = player.playbackMode
        defer { player.stop(); player.choosePlaybackMode(originalMode); try? FileManager.default.removeItem(at:directory) }
        player.choosePlaybackMode(.listLoop)
        let video = Video(aid:0,bvid:"BV1GJ411x7h7",title:"公开测试视频",cover:nil,author:"",duration:0)
        let song = NetEaseSong(id:3374934807,title:"公开音频测试",artist:"",album:"",duration:0,cover:nil)
        player.playPlaylist([.bilibili(video),.netEase(song)])
        for (visit, expectedSource) in ["B 站","网易云音乐","B 站"].enumerated() {
            for _ in 0..<200 {
                if player.error != nil || (player.current?.sourceTitle == expectedSource && !player.isLoading && engine.currentTime().seconds > 0.1) { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            guard player.error == nil else { return XCTFail("双平台播放失败：\(player.error!)") }
            XCTAssertEqual(player.current?.sourceTitle,expectedSource)
            XCTAssertFalse(player.isLoading)
            XCTAssertGreaterThan(engine.currentTime().seconds,0.1)
            guard player.current?.sourceTitle == expectedSource, player.duration > 1 else { return }
            if visit < 2 {
                player.seek(player.duration - 0.4)
                try await Task.sleep(for:.milliseconds(600))
            }
        }
    }

    func testPublicNetEaseStreamContainsOnlyAudioAndAdvances() async throws {
        guard ProcessInfo.processInfo.environment["BILIAUDIO_NETEASE_LIVE_TESTS"] == "1" else {
            throw XCTSkip("需显式启用真实网易云音频测试")
        }
        let stream = try await NetEaseClient().playback(for: 3374934807)
        let source = try NativeAudioSource(netEaseURL: stream.url)
        let asset = source.asset
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil); source.cancel(); asset.cancelLoading() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            asset.cancelLoading(); player.currentItem?.cancelPendingSeeks()
            player.pause(); player.replaceCurrentItem(with: nil)
        }
        defer { deadline.cancel() }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertFalse(audio.isEmpty)
        XCTAssertTrue(video.isEmpty)
        let duration = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(duration, 170)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        player.play()
        for _ in 0..<50 {
            if player.currentTime().seconds > 0.25 || player.currentItem?.status == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25, "网易云音频应实际推进时间")
    }

    func testNetEaseMediaRedirectCannotReachUntrustedHost() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetEaseMediaRedirectProtocol.self]
        NetEaseMediaRedirectProtocol.reset()
        let source = try NativeAudioSource(netEaseURL: XCTUnwrap(URL(string: "https://m701.music.126.net/fixture.mp3")), configuration: configuration)
        defer { source.cancel(); source.asset.cancelLoading() }
        var timedOut = false
        let deadline = Task {
            try await Task.sleep(for: .seconds(5))
            timedOut = true; source.cancel(); source.asset.cancelLoading()
        }
        defer { deadline.cancel() }
        do {
            let audio = try await source.asset.loadTracks(withMediaType: .audio)
            XCTAssertTrue(audio.isEmpty)
        } catch {}
        XCTAssertFalse(timedOut, "应由来源检查拒绝重定向，而非等到超时")
        XCTAssertGreaterThan(NetEaseMediaRedirectProtocol.originCount, 0)
        XCTAssertEqual(NetEaseMediaRedirectProtocol.destinationCount, 0)
    }

    func testSeekingUpdatesProgressWithoutInvalidatingTheWholePlayer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("progress.wav")
        try Self.silentWAV().write(to: file)
        let player = AudioPlayer(client: BiliClient(), sources: SourceLibrary(directory: directory.appendingPathComponent("Sources")))
        defer { player.stop() }
        player.play(try ExternalAudio(title: "Progress fixture", url: file, kind: .file))
        for _ in 0..<50 {
            if !player.isLoading && player.duration > 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        player.pause()
        XCTAssertNil(player.error)
        XCTAssertGreaterThan(player.duration, 3)
        var wholePlayerUpdates = 0
        let observation = player.objectWillChange.sink { wholePlayerUpdates += 1 }
        defer { observation.cancel() }
        let progressChanged = expectation(description: "Progress observers receive the seek")
        withObservationTracking { _ = player.elapsed } onChange: { progressChanged.fulfill() }
        player.seek(3)
        XCTAssertEqual(player.elapsed, 3, accuracy: 0.01)
        XCTAssertEqual(wholePlayerUpdates, 0, "A progress change must not redraw library and navigation")
        await fulfillment(of: [progressChanged], timeout: 0.3)
    }

    func testProtectedWAVPlaysAudioWithoutVideoAndSeeks() async throws {
        let wav = Self.silentWAV()
        let server = try MediaLoopbackServer { request in
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.path, "/Music/silence.wav")
            XCTAssertNil(request.headers["cookie"])
            XCTAssertNil(request.headers["referer"])
            guard request.headers["authorization"] == "Basic bXVzaWM6Zml4dHVyZQ==" else {
                XCTFail("Protected media must carry the configured Basic authentication")
                return .init(status: 401)
            }
            guard let range = request.headers["range"], range.hasPrefix("bytes=") else {
                XCTFail("Native media must request a byte range")
                return .init(status: 400)
            }
            let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let start = Int(bounds[0]), start >= 0, start < wav.count else {
                return .init(status: 416, headers: ["Content-Range": "bytes */\(wav.count)"])
            }
            let end = min(Int(bounds[1]) ?? (wav.count - 1), wav.count - 1)
            guard end >= start else { return .init(status: 416) }
            return .init(status: 206, headers: ["Content-Type": "audio/wav", "Accept-Ranges": "bytes", "Content-Range": "bytes \(start)-\(end)/\(wav.count)"], body: wav.subdata(in: start..<(end + 1)))
        }
        defer { server.stop() }
        let connection = try NASConnection(name: "Local fixture", baseURL: server.baseURL, username: "music")
        let source = try NativeAudioSource(url: server.baseURL.appendingPathComponent("silence.wav"), connection: connection, password: "fixture")
        defer { source.cancel(); source.asset.cancelLoading() }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        let deadline = Task {
            try await Task.sleep(for: .seconds(12))
            source.cancel()
            source.asset.cancelLoading()
            player.currentItem?.cancelPendingSeeks()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        defer { deadline.cancel() }

        let playable = try await source.asset.load(.isPlayable)
        let audioTracks = try await source.asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await source.asset.loadTracks(withMediaType: .video)
        XCTAssertTrue(playable)
        XCTAssertEqual(audioTracks.count, 1)
        XCTAssertTrue(videoTracks.isEmpty)
        let duration = try await source.asset.load(.duration)
        XCTAssertEqual(duration.seconds, 6, accuracy: 0.05)

        player.replaceCurrentItem(with: AVPlayerItem(asset: source.asset))
        player.play()
        for _ in 0..<40 {
            if player.currentTime().seconds > 0.25 || player.currentItem?.status == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25, "Muted audio did not advance; requested ranges: \(server.requestedRanges)")
        player.pause()
        let sought = await player.seek(to: CMTime(seconds: 3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(sought)
        XCTAssertEqual(player.currentTime().seconds, 3, accuracy: 0.1)
        player.play()
        for _ in 0..<30 {
            if player.currentTime().seconds > 3.25 || player.currentItem?.status == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 3.25, "Audio did not resume after seek; requested ranges: \(server.requestedRanges)")
        XCTAssertGreaterThan(server.requestCount, 0)
    }

    func testRejectedMediaPreservesHTTPFailureForThePlayer() async throws {
        let server = try MediaLoopbackServer { _ in .init(status: 403) }
        defer { server.stop() }
        let connection = try NASConnection(name: "Denied fixture", baseURL: server.baseURL, username: "music")
        let source = try NativeAudioSource(url: server.baseURL.appendingPathComponent("denied.mp3"), connection: connection, password: "fixture")
        defer { source.cancel(); source.asset.cancelLoading() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(5))
            source.asset.cancelLoading()
        }
        defer { deadline.cancel() }
        _ = try? await source.asset.loadTracks(withMediaType: .audio)
        XCTAssertGreaterThan(server.requestCount, 0)
        let failure = try XCTUnwrap(source.error)
        XCTAssertTrue(failure.localizedDescription.contains("403"))
        XCTAssertFalse(failure.localizedDescription.contains("biliaudio://"))
        XCTAssertFalse(failure.localizedDescription.contains(server.baseURL.absoluteString))
    }

    func testProtectedMediaRefusesCrossOriginRedirectWithoutLeakingRequest() async throws {
        let destination = try MediaLoopbackServer { _ in
            XCTFail("A cross-origin media redirect must never reach its destination")
            return .init(status: 200, headers: ["Content-Type": "audio/wav"], body: Self.silentWAV())
        }
        defer { destination.stop() }
        let origin = try MediaLoopbackServer { request in
            XCTAssertEqual(request.headers["authorization"], "Basic bXVzaWM6Zml4dHVyZQ==")
            XCTAssertNil(request.headers["cookie"])
            XCTAssertNil(request.headers["referer"])
            return .init(status: 302, headers: ["Location": destination.baseURL.appendingPathComponent("silence.wav").absoluteString])
        }
        defer { origin.stop() }
        let connection = try NASConnection(name: "Local fixture", baseURL: origin.baseURL, username: "music")
        let source = try NativeAudioSource(url: origin.baseURL.appendingPathComponent("silence.wav"), connection: connection, password: "fixture")
        defer { source.cancel(); source.asset.cancelLoading() }
        var timedOut = false
        let deadline = Task {
            try await Task.sleep(for: .seconds(8))
            timedOut = true
            source.cancel()
            source.asset.cancelLoading()
        }
        defer { deadline.cancel() }
        do {
            let tracks = try await source.asset.loadTracks(withMediaType: .audio)
            XCTAssertTrue(tracks.isEmpty, "Redirected media must not load an audio track")
        } catch { }
        XCTAssertFalse(timedOut, "Redirect rejection must finish before the test deadline")
        XCTAssertGreaterThan(origin.requestCount, 0)
        XCTAssertEqual(destination.requestCount, 0)
    }

    func testPreviousFromRadioAfterThreeSecondsSelectsPrecedingSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let wav = Self.silentWAV()
        let precedingURL = directory.appendingPathComponent("preceding.wav")
        try wav.write(to: precedingURL)
        let server = try MediaLoopbackServer { request in
            guard let range = request.headers["range"], range.hasPrefix("bytes=") else {
                return .init(status: 200, headers: ["Content-Type": "audio/wav", "Accept-Ranges": "bytes"], body: wav)
            }
            let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let start = Int(bounds[0]), start >= 0, start < wav.count else {
                return .init(status: 416, headers: ["Content-Range": "bytes */\(wav.count)"])
            }
            let end = min(Int(bounds[1]) ?? (wav.count - 1), wav.count - 1)
            guard end >= start else { return .init(status: 416) }
            return .init(status: 206, headers: ["Content-Type": "audio/wav", "Accept-Ranges": "bytes", "Content-Range": "bytes \(start)-\(end)/\(wav.count)"], body: wav.subdata(in: start..<(end + 1)))
        }
        defer { server.stop() }
        let library = SourceLibrary(directory: directory.appendingPathComponent("Sources"))
        let player = AudioPlayer(client: BiliClient(), sources: library)
        defer { player.stop() }
        let preceding = try ExternalAudio(title: "Preceding local audio", url: precedingURL, kind: .file)
        let radio = try ExternalAudio(title: "Loopback radio", url: server.baseURL.appendingPathComponent("silence.wav"), kind: .radio)
        player.enqueue(preceding)
        player.enqueue(radio)
        for _ in 0..<30 {
            if player.queue.items.count == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(player.queue.items.count, 2)
        guard player.queue.items.count == 2 else { return }
        player.selectQueueItem(1)
        for _ in 0..<80 {
            if player.elapsed > 3 || player.error != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard player.elapsed > 3 else { return XCTFail("Radio did not reach the regression trigger: \(player.error ?? "playback stalled"); requested ranges: \(server.requestedRanges); request count: \(server.requestCount)") }
        XCTAssertEqual(player.current?.id, PlaybackItem.external(radio).id)
        XCTAssertTrue(player.current?.isLive == true)
        player.previous()
        XCTAssertEqual(player.current?.id, PlaybackItem.external(preceding).id)
    }

    private static func silentWAV() -> Data {
        let sampleRate: UInt32 = 44_100
        let pcmSize: UInt32 = sampleRate * 6 * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(pcmSize + 36)
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(pcmSize)
        data.append(Data(repeating: 0, count: Int(pcmSize)))
        return data
    }
}

private final class MediaLoopbackServer {
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        init(_ text: String) {
            let lines = text.components(separatedBy: "\r\n")
            let first = (lines.first ?? "").split(separator: " ")
            method = first.first.map(String.init) ?? ""
            path = first.count > 1 ? String(first[1]) : ""
            headers = Dictionary(lines.dropFirst().compactMap { line -> (String, String)? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                return (String(line[..<colon]).lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }, uniquingKeysWith: { _, latest in latest })
        }
    }
    struct Response {
        let status: Int
        var headers: [String: String] = [:]
        var body = Data()
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "NativeSourceTests.loopback")
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var ranges: [String] = []
    private var requests = 0
    private(set) var baseURL: URL!
    var requestCount: Int { queue.sync { requests } }
    var requestedRanges: [String] { queue.sync { ranges } }

    init(handler: @escaping (Request) -> Response) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { connection in
            self.connections[ObjectIdentifier(connection)] = connection
            connection.start(queue: self.queue)
            self.receive(connection, data: Data(), handler: handler)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, let port = listener.port else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        baseURL = URL(string: "http://127.0.0.1:\(port.rawValue)/Music/")!
    }

    private func receive(_ connection: NWConnection, data: Data, handler: @escaping (Request) -> Response) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { next, _, complete, error in
            var data = data
            if let next { data.append(next) }
            guard data.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete || error != nil || data.count > 65_536 { self.close(connection); return }
                self.receive(connection, data: data, handler: handler)
                return
            }
            let request = Request(String(decoding: data, as: UTF8.self))
            self.requests += 1
            if let range = request.headers["range"] { self.ranges.append(range) }
            let response = handler(request)
            let reason = [200: "OK", 206: "Partial Content", 302: "Found", 400: "Bad Request", 401: "Unauthorized", 416: "Range Not Satisfiable"][response.status] ?? "Error"
            var header = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n"
            for (name, value) in response.headers { header += "\(name): \(value)\r\n" }
            var output = Data((header + "\r\n").utf8)
            output.append(response.body)
            connection.send(content: output, completion: .contentProcessed { _ in self.close(connection) })
        }
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    func stop() {
        listener.cancel()
        listener.newConnectionHandler = nil
        queue.sync {
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }
}

private final class NetEaseMediaRedirectProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var origins = 0
    private static var destinations = 0
    static var originCount: Int { lock.withLock { origins } }
    static var destinationCount: Int { lock.withLock { destinations } }
    static func reset() { lock.withLock { origins = 0; destinations = 0 } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
        if request.url?.host == "m701.music.126.net" {
            Self.lock.withLock { Self.origins += 1 }
            let destination = URL(string: "https://untrusted.example/fixture.mp3")!
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
        } else {
            Self.lock.withLock { Self.destinations += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        }
    }
    override func stopLoading() {}
}
