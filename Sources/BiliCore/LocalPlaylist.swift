import Foundation

public enum LocalPlaylistTrack: Codable, Identifiable, Equatable, Sendable {
    case bilibili(Video)
    case netEase(NetEaseSong)

    public var id: String {
        switch self { case .bilibili(let video): return "bili:\(video.bvid)"; case .netEase(let song): return "netease:\(song.id)" }
    }
    public var title: String {
        switch self { case .bilibili(let video): return video.title; case .netEase(let song): return song.title }
    }
    public var artist: String {
        switch self { case .bilibili(let video): return video.author; case .netEase(let song): return song.artist }
    }
    public var cover: URL? {
        switch self { case .bilibili(let video): return video.cover; case .netEase(let song): return song.cover }
    }
    public var sourceTitle: String {
        switch self { case .bilibili: return "B 站"; case .netEase: return "网易云音乐" }
    }
}

public struct LocalPlaylist: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var tracks: [LocalPlaylistTrack]

    public init(id: UUID = UUID(), name: String, tracks: [LocalPlaylistTrack] = []) {
        self.id = id; self.name = name; self.tracks = tracks
    }
}
