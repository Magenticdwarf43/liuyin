import Foundation

public struct ExternalAudio: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case radio, file, webDAV }
    public let title: String
    public let artist: String
    public let url: URL
    public let kind: Kind
    public let connectionID: UUID?
    public var id: String { "\(kind.rawValue):\(connectionID?.uuidString ?? ""):\(url.absoluteString)" }

    public init(title: String, artist: String = "", url: URL, kind: Kind, connectionID: UUID? = nil) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              url.user == nil, url.password == nil,
              kind == .file ? url.isFileURL : (["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil),
              kind != .webDAV || connectionID != nil else { throw BiliError.message("音频名称或地址无效，请检查后重试。") }
        self.title = title; self.artist = artist; self.url = url; self.kind = kind; self.connectionID = connectionID
    }
}

public enum PlaybackItem: Identifiable, Equatable, Sendable {
    case bilibili(VideoPart)
    case external(ExternalAudio)
    case netEase(NetEaseSong)
    public var id: String {
        switch self { case .bilibili(let part): return "bili:\(part.id)"; case .external(let audio): return audio.id; case .netEase(let song): return "netease:\(song.id)" }
    }
    public var title: String {
        switch self { case .bilibili(let part): return part.video.title; case .external(let audio): return audio.title; case .netEase(let song): return song.title }
    }
    public var artist: String {
        switch self { case .bilibili(let part): return part.video.author; case .external(let audio): return audio.artist; case .netEase(let song): return song.artist }
    }
    public var subtitle: String {
        switch self { case .bilibili(let part): return part.title; case .external: return sourceTitle; case .netEase(let song): return song.album }
    }
    public var cover: URL? {
        switch self { case .bilibili(let part): return part.video.cover; case .netEase(let song): return song.cover; case .external: return nil }
    }
    public var duration: Double {
        switch self { case .bilibili(let part): return Double(part.duration); case .netEase(let song): return song.duration; case .external: return 0 }
    }
    public var isLive: Bool {
        if case .external(let audio) = self { return audio.kind == .radio }; return false
    }
    public var sourceTitle: String {
        switch self {
        case .bilibili: return "B 站"
        case .netEase: return "网易云音乐"
        case .external(let audio):
            switch audio.kind { case .radio: return "互联网电台"; case .file: return "本地音频"; case .webDAV: return "NAS" }
        }
    }

    public var netEaseSong: NetEaseSong? {
        if case .netEase(let song) = self { return song }; return nil
    }
}
