import AVFoundation
import Foundation

@MainActor
public enum NativeRadioSource {
    public static func prepare(url: URL) async throws -> AVPlayerItem {
        try Task.checkCancellation()
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { throw BiliError.message("电台地址无效，请使用不含账号密码的 HTTP 或 HTTPS 地址。") }
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        return try await prepare(asset: asset)
    }

    static func prepare(asset: AVURLAsset) async throws -> AVPlayerItem {
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        var prepared = false
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            if !prepared { asset.cancelLoading() }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while item.status == .unknown {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard item.status == .readyToPlay else { throw item.error ?? BiliError.message("无法读取电台音频，请稍后重试。") }
        // Live AAC can expose no asset tracks; the prepared item's tracks contain the stream types.
        try validate(mediaTypes: item.tracks.compactMap { $0.assetTrack?.mediaType })
        prepared = true
        // A new item avoids racing AVPlayer's asynchronous detachment from the probe player.
        return AVPlayerItem(asset: asset)
    }

    static func validate(mediaTypes: [AVMediaType]) throws {
        guard mediaTypes.contains(.audio), !mediaTypes.contains(.video) else {
            throw BiliError.message("这个电台地址没有返回可用的纯音频。")
        }
    }
}
