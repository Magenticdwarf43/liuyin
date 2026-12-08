import Foundation

public enum BiliError: LocalizedError {
    case message(String)
    case sessionExpired
    public var errorDescription: String? {
        if case .sessionExpired = self { return "登录已过期，请重新登录 B 站。" }
        if case let .message(message) = self { return message }
        return nil
    }
}

public struct AudioTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public let url: URL
    public let bandwidth: Double
    public let codec: String

    public init(id: Int, url: URL, bandwidth: Double, codec: String) {
        self.id = id; self.url = url; self.bandwidth = bandwidth; self.codec = codec
    }

    public var label: String {
        switch id {
        case 30251: return "Hi-Res 无损"
        case 30250: return "杜比音轨"
        case 30280: return "高音质 · AAC 192 kbps"
        case 30232: return "标准 · AAC 132 kbps"
        case 30216: return "流畅 · AAC 64 kbps"
        default: return "音频 · \(Int(bandwidth / 1000)) kbps"
        }
    }

    public var rank: Int { Self.rank(for: id) }
    public static func rank(for id: Int) -> Int {
        switch id {
        case 30216: return 0
        case 30232: return 1
        case 30280: return 2
        case 30250: return 3
        case 30251: return 4
        default: return 2
        }
    }

    public static func parse(dash: [String: Any]) throws -> [AudioTrack] {
        var entries = dash["audio"] as? [[String: Any]] ?? []
        if let flac = (dash["flac"] as? [String: Any])?["audio"] as? [String: Any] { entries.append(flac) }
        entries += (dash["dolby"] as? [String: Any])?["audio"] as? [[String: Any]] ?? []
        var seen = Set<Int>()
        let tracks = entries.compactMap { entry -> AudioTrack? in
            guard let id = entry["id"] as? Int,
                  let address = entry["baseUrl"] as? String ?? entry["base_url"] as? String,
                  let url = URL(string: address), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil,
                  let bandwidth = (entry["bandwidth"] as? NSNumber)?.doubleValue,
                  bandwidth > 0, bandwidth.isFinite, seen.insert(id).inserted else { return nil }
            return AudioTrack(id: id, url: url, bandwidth: bandwidth, codec: entry["codecs"] as? String ?? "")
        }.sorted { $0.rank > $1.rank }
        guard !tracks.isEmpty else { throw BiliError.message("这个视频没有可用的独立音轨。") }
        return tracks
    }
}

public enum QualityPreference: Equatable, Sendable {
    case automatic
    case manual(Int)
}

public struct Video: Codable, Identifiable, Equatable, Sendable {
    public let aid: Int
    public let bvid: String
    public let title: String
    public let cover: URL?
    public let author: String
    public let duration: Int
    public var id: String { bvid }
    public init(aid: Int, bvid: String, title: String, cover: URL?, author: String, duration: Int) {
        self.aid = aid; self.bvid = bvid; self.title = title
        self.cover = cover; self.author = author; self.duration = duration
    }
}

public struct VideoPart: Identifiable, Equatable, Sendable {
    public let video: Video
    public let cid: Int
    public let title: String
    public let duration: Int
    public var id: String { "\(video.bvid)-\(cid)" }
    public init(video: Video, cid: Int, title: String, duration: Int) {
        self.video = video; self.cid = cid; self.title = title; self.duration = duration
    }
}

public struct FavoriteFolder: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let count: Int
    public let containsVideo: Bool
    public init(id: Int, title: String, count: Int, containsVideo: Bool) {
        self.id = id; self.title = title; self.count = count; self.containsVideo = containsVideo
    }
}
