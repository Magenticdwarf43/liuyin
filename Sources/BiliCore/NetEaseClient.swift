import Foundation

public struct NetEaseSong: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let cover: URL?
    public var webURL: URL { URL(string: "https://music.163.com/#/song?id=\(id)")! }

    public init(id: Int, title: String, artist: String, album: String, duration: Double, cover: URL?) {
        self.id = id; self.title = title; self.artist = artist; self.album = album
        self.duration = duration; self.cover = cover
    }
}

public struct NetEasePlayback: Sendable {
    public let url: URL
    public let bitrate: Int
    public let duration: Double
    public let isPreview: Bool

    public init(url: URL, bitrate: Int, duration: Double, isPreview: Bool) {
        self.url = url; self.bitrate = bitrate; self.duration = duration; self.isPreview = isPreview
    }
}

public struct NetEaseAlbum: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let artist: String
    public let cover: URL?
    public let trackCount: Int
    public let releaseDate: Date?
    public var webURL: URL { URL(string: "https://music.163.com/#/album?id=\(id)")! }
}

public struct NetEaseAlbumDetail: Equatable, Sendable {
    public let album: NetEaseAlbum
    public let songs: [NetEaseSong]
}

public struct NetEaseLyrics: Sendable {
    public let text: String?
    public let translation: String?
    public let instrumental: Bool

    public init(text: String?, translation: String?, instrumental: Bool) {
        self.text = text; self.translation = translation; self.instrumental = instrumental
    }
}

public struct NetEaseAccount: Equatable, Sendable {
    public let id: Int
    public let name: String
}

public struct NetEasePlaylist: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let cover: URL?
    public let trackCount: Int
    public let creatorID: Int
    public let creatorName: String
    public var webURL: URL { URL(string: "https://music.163.com/#/playlist?id=\(id)")! }
}

public struct NetEasePlaylistPage: Sendable {
    public let playlists: [NetEasePlaylist]
    public let hasMore: Bool
    public let nextOffset: Int
}

public struct NetEasePlaylistDetail: Sendable {
    public let playlist: NetEasePlaylist
    public let trackIDs: [Int]
}

public enum NetEaseAuthenticationError: LocalizedError {
    case signedOut
    public var errorDescription: String? { "网易云登录已失效，请重新登录。" }
}

public actor NetEaseClient {
    private let session: URLSession
    private let ownsSession: Bool
    private var cookies: [String: String] = [:]
    private var sessionID = UUID()
    private var expiryHandler: (@Sendable (UUID) -> Void)?
    private static let maximumResponseSize = 4 * 1024 * 1024

    public init(session: URLSession? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        self.session = session ?? URLSession(configuration: configuration, delegate: NetEaseRedirectGuard(), delegateQueue: nil)
        ownsSession = session == nil
    }
    deinit { if ownsSession { session.invalidateAndCancel() } }

    @discardableResult
    public func updateCookies(_ cookies: [String: String]) -> UUID {
        self.cookies = Self.validCookies(cookies)
        sessionID = UUID()
        return sessionID
    }

    public func setExpiryHandler(_ handler: @escaping @Sendable (UUID) -> Void) { expiryHandler = handler }

    public static func validCookies(_ cookies: [String: String]) -> [String: String] {
        cookies.filter { ["MUSIC_U", "__csrf"].contains($0.key) && !$0.value.isEmpty && $0.value.utf8.count <= 8192 &&
            !$0.value.contains(";") && !$0.value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
    }

    public static func permitsLoginURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "music.163.com" || host.hasSuffix(".music.163.com")
    }

    public static func loginCookies(from cookies: [HTTPCookie]) -> [String: String] {
        var values: [String: String] = [:]
        for cookie in cookies {
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()).lowercased() : cookie.domain.lowercased()
            guard domain == "music.163.com", cookie.expiresDate.map({ $0 > Date() }) ?? true else { continue }
            values[cookie.name] = cookie.value
        }
        return validCookies(values)
    }

    public func account() async throws -> NetEaseAccount {
        let requestedSession = sessionID
        let root = try await get("/api/nuser/account/get", parameters: [:], authenticated: true)
        guard requestedSession == sessionID else { throw CancellationError() }
        if root["account"] is NSNull, root["profile"] is NSNull {
            if cookies["MUSIC_U"] != nil { expiryHandler?(requestedSession) }
            throw NetEaseAuthenticationError.signedOut
        }
        guard let account = root["account"] as? [String: Any], let profile = root["profile"] as? [String: Any] else {
            throw BiliError.message("网易云账号信息不完整，请稍后重新确认。")
        }
        guard let id = Self.integer(account["id"]), id > 0, Self.integer(profile["userId"]) == id,
              let name = Self.text(profile["nickname"]) else { throw BiliError.message("网易云账号信息不完整，请重新确认登录。") }
        return NetEaseAccount(id: id, name: name)
    }

    public func search(_ query: String) async throws -> [NetEaseSong] {
        try Task.checkCancellation()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let root = try await get("/api/cloudsearch/pc", parameters: ["s": query, "type": "1", "limit": "20"])
        guard let result = root["result"] as? [String: Any] else { throw BiliError.message("网易云没有返回完整的搜索结果，请稍后重试。") }
        guard result["songs"] == nil || result["songs"] is [[String: Any]] else { throw BiliError.message("网易云搜索结果格式无效。") }
        var seen = Set<Int>()
        return (result["songs"] as? [[String: Any]] ?? []).compactMap { row in
            guard let song = Self.songMetadata(row), seen.insert(song.id).inserted else { return nil }
            return song
        }
    }

    public func searchAlbums(_ query: String) async throws -> [NetEaseAlbum] {
        try Task.checkCancellation()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let root = try await get("/api/cloudsearch/pc", parameters: ["s": query, "type": "10", "limit": "20"])
        guard let result = root["result"] as? [String: Any],
              result["albums"] == nil || result["albums"] is [[String: Any]] else {
            throw BiliError.message("网易云没有返回完整的专辑搜索结果，请稍后重试。")
        }
        let rows = result["albums"] as? [[String: Any]] ?? []
        guard rows.count <= 20 else { throw BiliError.message("网易云专辑搜索结果过多，请重试。") }
        var seen = Set<Int>()
        return rows.compactMap { row in
            guard let album = Self.albumMetadata(row), seen.insert(album.id).inserted else { return nil }
            return album
        }
    }

    public func album(id: Int) async throws -> NetEaseAlbumDetail {
        guard id > 0 else { throw BiliError.message("网易云专辑编号无效。") }
        let root = try await get("/api/v1/album/\(id)", parameters: [:])
        guard let row = root["album"] as? [String: Any], let album = Self.albumMetadata(row), album.id == id,
              let rows = root["songs"] as? [[String: Any]], rows.count == album.trackCount else {
            throw BiliError.message("网易云没有返回完整的专辑，请稍后重试。")
        }
        var seen = Set<Int>()
        let songs = try rows.map { row -> NetEaseSong in
            guard let song = Self.songMetadata(row), seen.insert(song.id).inserted else {
                throw BiliError.message("网易云专辑曲目资料不完整，请稍后重试。")
            }
            return song
        }
        return NetEaseAlbumDetail(album: album, songs: songs)
    }

    public func playback(for id: Int) async throws -> NetEasePlayback {
        guard id > 0 else { throw BiliError.message("网易云歌曲编号无效。") }
        let requestedSession = sessionID
        let root = try await get("/api/song/enhance/player/url", parameters: ["ids": "[\(id)]", "br": "320000"], authenticated: true)
        guard requestedSession == sessionID else { throw CancellationError() }
        guard let rows = root["data"] as? [[String: Any]], let row = rows.first(where: { Self.integer($0["id"]) == id }),
              Self.integer(row["code"]) == 200, let address = row["url"] as? String,
              let url = Self.officialMediaURL(address), let bitrate = Self.integer(row["br"]), bitrate > 0 else {
            throw unavailableSong()
        }
        let trial = row["freeTrialInfo"]
        let isPreview = trial != nil && !(trial is NSNull)
        var duration = Self.seconds(row["time"]) ?? 0
        if let interval = trial as? [String: Any], let start = Self.number(interval["start"])?.doubleValue,
           let end = Self.number(interval["end"])?.doubleValue, start.isFinite, end.isFinite, start >= 0, end > start {
            duration = end - start
        }
        return NetEasePlayback(url: url, bitrate: bitrate, duration: duration, isPreview: isPreview)
    }

    public func recommendedSongs() async throws -> [NetEaseSong] {
        let root = try await get("/api/v3/discovery/recommend/songs", parameters: [:], authenticated: true)
        guard let data = root["data"] as? [String: Any],
              let rows = data["dailySongs"] as? [[String: Any]], rows.count <= 100 else {
            throw BiliError.message("网易云没有返回完整的每日推荐，请稍后重试。")
        }
        var songs: [NetEaseSong] = []
        var seen = Set<Int>()
        for row in rows {
            guard let song = Self.songMetadata(row) else {
                throw BiliError.message("网易云推荐歌曲资料不完整，请稍后重试。")
            }
            if seen.insert(song.id).inserted { songs.append(song) }
        }
        return songs
    }

    public func playlists(userID: Int, offset: Int = 0) async throws -> NetEasePlaylistPage {
        guard userID > 0, offset >= 0, offset <= Int.max - 30 else { throw BiliError.message("网易云歌单分页参数无效。") }
        let root = try await get("/api/user/playlist", parameters: ["uid": String(userID), "offset": String(offset), "limit": "30"], authenticated: true)
        // The first page includes liked music in addition to the requested pagination slots.
        guard let rows = root["playlist"] as? [[String: Any]], rows.count <= (offset == 0 ? 31 : 30),
              let more = root["more"] as? Bool, !more || !rows.isEmpty else {
            throw BiliError.message("网易云没有返回完整的歌单列表，请重试。")
        }
        return NetEasePlaylistPage(playlists: try rows.map(Self.playlistMetadata), hasMore: more, nextOffset: offset + 30)
    }

    public func playlist(id: Int) async throws -> NetEasePlaylistDetail {
        guard id > 0 else { throw BiliError.message("网易云歌单编号无效。") }
        let root = try await get("/api/v6/playlist/detail", parameters: ["id": String(id), "n": "0", "s": "0"], authenticated: true)
        guard let row = root["playlist"] as? [String: Any] else { throw BiliError.message("网易云没有返回完整的歌单，请重试。") }
        let playlist = try Self.playlistMetadata(row)
        guard playlist.id == id, let rows = row["trackIds"] as? [[String: Any]] else { throw BiliError.message("网易云返回的歌单曲目不完整，请重试。") }
        let ids = rows.compactMap { Self.integer($0["id"]) }.filter { $0 > 0 }
        guard ids.count == playlist.trackCount, ids.count == rows.count, Set(ids).count == ids.count else {
            throw BiliError.message("网易云没有返回全部歌单曲目，请在官方页面查看或稍后重试。")
        }
        return NetEasePlaylistDetail(playlist: playlist, trackIDs: ids)
    }

    public func songs(ids: [Int]) async throws -> [NetEaseSong] {
        guard ids.count <= 100, ids.allSatisfy({ $0 > 0 }), Set(ids).count == ids.count else { throw BiliError.message("网易云歌曲批次无效。") }
        guard !ids.isEmpty else { return [] }
        let root = try await get("/api/song/detail", parameters: ["ids": "[" + ids.map(String.init).joined(separator: ",") + "]"], authenticated: true)
        guard let rows = root["songs"] as? [[String: Any]], rows.count <= ids.count else { throw BiliError.message("网易云返回的歌曲资料无效，请重试。") }
        var songs: [Int: NetEaseSong] = [:]
        for row in rows {
            guard let song = Self.songMetadata(row), ids.contains(song.id), songs[song.id] == nil else { throw BiliError.message("网易云返回的歌曲资料不完整，请重试。") }
            songs[song.id] = song
        }
        return ids.compactMap { songs[$0] }
    }

    public func playlistSongs(id: Int) async throws -> [NetEaseSong] {
        let token = sessionID
        let detail = try await playlist(id: id)
        guard sessionID == token else { throw CancellationError() }
        var result: [NetEaseSong] = []
        for offset in stride(from: 0, to: detail.trackIDs.count, by: 100) {
            result += try await songs(ids: Array(detail.trackIDs.dropFirst(offset).prefix(100)))
            try Task.checkCancellation()
            guard sessionID == token else { throw CancellationError() }
        }
        return result
    }

    public func lyrics(for id: Int) async throws -> NetEaseLyrics {
        guard id > 0 else { throw BiliError.message("网易云歌曲编号无效。") }
        let root = try await get("/api/song/lyric", parameters: ["id": String(id), "lv": "-1", "kv": "-1", "tv": "-1"])
        let instrumental = root["nolyric"] as? Bool == true
        let original = (root["lrc"] as? [String: Any])?["lyric"] as? String
        let translation = (root["tlyric"] as? [String: Any])?["lyric"] as? String
        return NetEaseLyrics(text: instrumental || Self.text(original) == nil ? nil : original,
                             translation: instrumental || Self.text(translation) == nil ? nil : translation,
                             instrumental: instrumental)
    }

    private func unavailableSong() -> BiliError {
        BiliError.message(cookies["MUSIC_U"] == nil ? "这首歌曲暂不可免登录播放，请登录网易云后重试。" : "当前账号暂不可播放这首歌曲，请打开网易云官方页面查看权限。")
    }

    private static func playlistMetadata(_ row: [String: Any]) throws -> NetEasePlaylist {
        guard let id = integer(row["id"]), id > 0, let title = text(row["name"]),
              let count = integer(row["trackCount"]), count >= 0,
              let creator = row["creator"] as? [String: Any], let creatorID = integer(creator["userId"]), creatorID > 0 else {
            throw BiliError.message("网易云返回的歌单资料不完整，请重试。")
        }
        return NetEasePlaylist(id: id, title: title, cover: (row["coverImgUrl"] as? String).flatMap(officialMediaURL),
                               trackCount: count, creatorID: creatorID, creatorName: text(creator["nickname"]) ?? "")
    }

    private static func songMetadata(_ row: [String: Any]) -> NetEaseSong? {
        guard let id = integer(row["id"]), id > 0, let title = text(row["name"]),
              let duration = seconds(row["dt"]) ?? seconds(row["duration"]) else { return nil }
        let artists = (row["ar"] as? [[String: Any]] ?? row["artists"] as? [[String: Any]] ?? []).compactMap { text($0["name"]) }.joined(separator: " / ")
        let album = row["al"] as? [String: Any] ?? row["album"] as? [String: Any] ?? [:]
        return NetEaseSong(id: id, title: title, artist: artists, album: text(album["name"]) ?? "", duration: duration,
                           cover: (album["picUrl"] as? String).flatMap(officialMediaURL))
    }

    private static func albumMetadata(_ row: [String: Any]) -> NetEaseAlbum? {
        guard let id = integer(row["id"]), id > 0, let title = text(row["name"]),
              let count = integer(row["size"]), count >= 0 else { return nil }
        let artists = (row["artists"] as? [[String: Any]] ?? []).compactMap { text($0["name"]) }
        let artist = artists.isEmpty ? text((row["artist"] as? [String: Any])?["name"]) ?? "" : artists.joined(separator: " / ")
        let release = seconds(row["publishTime"]).flatMap { $0 < 253_402_300_800 ? Date(timeIntervalSince1970: $0) : nil }
        return NetEaseAlbum(id: id, title: title, artist: artist,
                           cover: (row["picUrl"] as? String).flatMap(officialMediaURL), trackCount: count, releaseDate: release)
    }

    private func get(_ path: String, parameters: [String: String], authenticated: Bool = false) async throws -> [String: Any] {
        try Task.checkCancellation()
        var components = URLComponents(string: "https://music.163.com" + path)!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let requestedSession = sessionID
        var request = Self.request(components.url!)
        if authenticated {
            var requestCookies = cookies
            // The web playback API otherwise issues account URLs that its CDN rejects with 403.
            if path == "/api/song/enhance/player/url" { requestCookies["os"] = "pc" }
            if !requestCookies.isEmpty {
                request.setValue(requestCookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
            }
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, let finalURL = http.url, Self.isAPIURL(finalURL) else {
                throw BiliError.message("网易云返回了无法识别的响应。")
            }
            if http.statusCode == 429 { throw Self.rateLimit(http) }
            guard http.statusCode == 200 else { throw BiliError.message("网易云请求失败（HTTP \(http.statusCode)），请稍后重试。") }
            guard http.expectedContentLength <= Self.maximumResponseSize else { throw BiliError.message("网易云返回的数据过大，请缩小搜索范围后重试。") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maximumResponseSize else { throw BiliError.message("网易云返回的数据过大，请缩小搜索范围后重试。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            if authenticated, requestedSession != sessionID { throw CancellationError() }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let code = Self.integer(root["code"]) else {
                throw BiliError.message("网易云返回的数据格式无效，请稍后重试。")
            }
            if code == 429 { throw Self.rateLimit(http) }
            if authenticated, code == 301 || code == 302 {
                if cookies["MUSIC_U"] != nil { expiryHandler?(requestedSession) }
                throw NetEaseAuthenticationError.signedOut
            }
            if code == -110 || code == 404 { throw unavailableSong() }
            guard code == 200 else { throw BiliError.message("网易云暂时无法完成请求（\(code)），请稍后重试。") }
            return root
        } catch {
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let error = error as? BiliError { throw error }
            if let error = error as? NetEaseAuthenticationError { throw error }
            if error is DecodingError || (error as NSError).domain == NSCocoaErrorDomain { throw BiliError.message("网易云返回的数据格式无效，请稍后重试。") }
            throw BiliError.message("无法连接网易云，请检查网络后重试。")
        }
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain;q=0.9", forHTTPHeaderField: "Accept")
        return request
    }

    static func isAPIURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "music.163.com" &&
        (url.port == nil || url.port == 443) && url.user == nil && url.password == nil && url.fragment == nil
    }

    public static func permitsMediaURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", let host = components.host?.lowercased(),
              ["music.126.net", "music.163.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              components.user == nil, components.password == nil, components.fragment == nil,
              components.port == nil || components.port == 443 else { return false }
        return true
    }

    private static func officialMediaURL(_ address: String) -> URL? {
        guard var components = URLComponents(string: address), let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.port == nil || components.port == (scheme == "http" ? 80 : 443) else { return nil }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        guard let url = components.url, permitsMediaURL(url) else { return nil }
        return url
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    private static func number(_ value: Any?) -> NSNumber? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value
    }
    private static func integer(_ value: Any?) -> Int? { number(value).flatMap { $0 as? Int } }
    private static func seconds(_ value: Any?) -> Double? {
        guard let milliseconds = number(value)?.doubleValue, milliseconds.isFinite, milliseconds >= 0 else { return nil }
        return milliseconds / 1000
    }
    private static func rateLimit(_ response: HTTPURLResponse) -> BiliError {
        var seconds: Int?
        if let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            seconds = Int(value).flatMap { $0 >= 0 ? $0 : nil }
            if seconds == nil {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                if let date = formatter.date(from: value) {
                    let interval = ceil(date.timeIntervalSinceNow)
                    if interval >= 0, interval < Double(Int.max / 2) { seconds = Int(interval) }
                }
            }
        }
        return BiliError.message("网易云请求过于频繁，请" + (seconds.map { "在 \($0) 秒后" } ?? "稍后") + "重试。")
    }
}

final class NetEaseRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, NetEaseClient.isAPIURL(url) else { completionHandler(nil); return }
        completionHandler(NetEaseClient.request(url))
    }
}
