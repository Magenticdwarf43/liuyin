import Foundation
import CryptoKit

public struct VideoPage: Sendable {
    public let videos: [Video]
    public let hasMore: Bool
}

public struct Account: Sendable {
    public let id: Int
    public let name: String
}

public enum WBI {
    public static func query(_ parameters: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed)! }
        return parameters.sorted { $0.key < $1.key }.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
    }

    public static func sign(parameters: [String: String], imageKey: String, subKey: String, timestamp: Int) -> [String: String] {
        let table = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13,37,48,7,16,24,55,40,61,26,17,0,1,60,51,30,4,22,25,54,21,56,59,6,63,57,62,11,36,20,34,44,52]
        let origin = Array(imageKey + subKey)
        let key = String(table.filter { $0 < origin.count }.prefix(32).map { origin[$0] })
        var values = parameters.mapValues { String($0.filter { !"!'()*".contains($0) }) }
        values["wts"] = String(timestamp)
        values.removeValue(forKey: "w_rid")
        let digest = Insecure.MD5.hash(data: Data((query(values) + key).utf8))
        values["w_rid"] = digest.map { String(format: "%02x", $0) }.joined()
        return values
    }
}

public actor BiliClient {
    private let session: URLSession
    private var cookies: [String: String]
    private var sessionID = UUID()
    private var expiryHandler: (@Sendable (UUID) -> Void)?
    private var keys: (image: String, sub: String, obtained: Date)?
    public static let cookieNames: Set<String> = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "buvid3", "buvid4", "b_nut"]

    public init(session: URLSession? = nil, cookies: [String: String] = [:]) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.allowsCellularAccess = true
        config.timeoutIntervalForRequest = 20
        self.session = session ?? URLSession(configuration: config, delegate: APIRedirectGuard(), delegateQueue: nil)
        self.cookies = Self.validCookies(cookies)
    }

    @discardableResult
    public func updateCookies(_ cookies: [String: String]) -> UUID {
        self.cookies = Self.validCookies(cookies)
        keys = nil
        sessionID = UUID()
        return sessionID
    }

    public func setExpiryHandler(_ handler: @escaping @Sendable (UUID) -> Void) { expiryHandler = handler }

    private static func validCookies(_ cookies: [String: String]) -> [String: String] {
        cookies.filter { cookieNames.contains($0.key) && !$0.value.isEmpty && !$0.value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } && !$0.value.contains(";") }
    }

    private func raw(_ path: String, parameters: [String: String] = [:], post: Bool = false, signed: Bool = false, allowLoggedOut: Bool = false) async throws -> [String: Any] {
        var values = parameters
        if signed {
            let current = try await wbiKeys()
            values = WBI.sign(parameters: values, imageKey: current.image, subKey: current.sub, timestamp: Int(Date().timeIntervalSince1970))
        }
        var components = URLComponents(string: "https://api.bilibili.com" + path)!
        if !post { components.percentEncodedQuery = WBI.query(values) }
        var request = URLRequest(url: components.url!)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        if !cookies.isEmpty {
            request.setValue(cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        if post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(WBI.query(values).utf8)
        }
        let requestedSession = sessionID
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard requestedSession == sessionID else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw BiliError.message("B 站返回了无法识别的响应。") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 412 { throw BiliError.message("B 站要求验证（HTTP 412），请登录后重试，或稍后再试。") }
            throw BiliError.message("B 站请求失败（HTTP \(http.statusCode)），请稍后重试。")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BiliError.message("B 站返回的数据格式不完整。") }
        return try payload(root, allowLoggedOut: allowLoggedOut)
    }

    private func payload(_ root: [String: Any], allowLoggedOut: Bool) throws -> [String: Any] {
        guard let code = root["code"] as? Int else { throw BiliError.message("B 站返回的数据格式不完整。") }
        if code == -101, allowLoggedOut, cookies["SESSDATA"] == nil { return root["data"] as? [String: Any] ?? [:] }
        if code == -101 || code == -111 {
            if cookies["SESSDATA"] != nil { expiryHandler?(sessionID) }
            throw BiliError.sessionExpired
        }
        guard code == 0 else { throw BiliError.message("B 站暂时无法完成操作（\(code)），请检查账号权限或稍后重试。") }
        return root["data"] as? [String: Any] ?? [:]
    }

    private func wbiKeys() async throws -> (image: String, sub: String, obtained: Date) {
        if let keys, Date().timeIntervalSince(keys.obtained) < 300 { return keys }
        let data = try await raw("/x/web-interface/nav", allowLoggedOut: true)
        guard let images = data["wbi_img"] as? [String: String],
              let imageURL = URL(string: images["img_url"] ?? ""), let subURL = URL(string: images["sub_url"] ?? "") else {
            throw BiliError.message("暂时无法获取搜索凭据，请稍后重试。")
        }
        let image = imageURL.deletingPathExtension().lastPathComponent
        let sub = subURL.deletingPathExtension().lastPathComponent
        guard image.count == 32, sub.count == 32 else { throw BiliError.message("B 站搜索凭据已变化，请稍后重试。") }
        let result = (image: image, sub: sub, obtained: Date())
        keys = result
        return result
    }

    public func account() async throws -> Account {
        let data = try await raw("/x/web-interface/nav")
        guard data["isLogin"] as? Bool == true, let id = data["mid"] as? Int, let name = data["uname"] as? String else { throw BiliError.message("请先登录 B 站账号。") }
        return Account(id: id, name: name)
    }

    public func search(_ keyword: String, page: Int) async throws -> VideoPage {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return VideoPage(videos: [], hasMore: false) }
        let data = try await raw("/x/web-interface/wbi/search/type", parameters: ["search_type": "video", "keyword": keyword, "page": String(max(1, page))], signed: true)
        guard let count = data["numResults"] as? Int else { throw BiliError.message("B 站没有返回完整的搜索结果，请登录验证后重试。") }
        let rows = data["result"] as? [[String: Any]] ?? []
        if rows.isEmpty && count > 0 { throw BiliError.message("B 站暂未返回视频列表，请稍后重试。") }
        let videos = rows.compactMap(Self.video)
        return VideoPage(videos: videos, hasMore: page * 20 < count)
    }

    public func folders(videoAid: Int? = nil) async throws -> [FavoriteFolder] {
        let account = try await account()
        var parameters = ["up_mid": String(account.id), "type": "2"]
        if let videoAid { parameters["rid"] = String(videoAid) }
        let data = try await raw("/x/v3/fav/folder/created/list-all", parameters: parameters)
        return (data["list"] as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["id"] as? Int, let title = row["title"] as? String else { return nil }
            return FavoriteFolder(id: id, title: title, count: row["media_count"] as? Int ?? 0, containsVideo: row["fav_state"] as? Int == 1)
        }
    }

    public func folderVideos(id: Int, page: Int) async throws -> VideoPage {
        let data = try await raw("/x/v3/fav/resource/list", parameters: ["media_id": String(id), "pn": String(page), "ps": "20", "order": "mtime", "platform": "web"])
        let videos = (data["medias"] as? [[String: Any]] ?? []).filter { $0["type"] as? Int == 2 }.compactMap(Self.video)
        let hasMore = (data["has_more"] as? NSNumber)?.boolValue ?? false
        return VideoPage(videos: videos, hasMore: hasMore)
    }

    public func allFolderVideos(id: Int) async throws -> [Video] {
        let token = sessionID
        var videos: [Video] = []
        var seen = Set<String>()
        for number in 1...2500 {
            let page = try await folderVideos(id: id, page: number)
            try Task.checkCancellation()
            guard sessionID == token else { throw CancellationError() }
            videos += page.videos.filter { seen.insert($0.id).inserted }
            if !page.hasMore { return videos }
        }
        throw BiliError.message("收藏夹分页未能结束，请刷新后重试。")
    }

    public func parts(for video: Video) async throws -> [VideoPart] {
        let data = try await raw("/x/web-interface/view", parameters: ["bvid": video.bvid])
        let parts = (data["pages"] as? [[String: Any]] ?? []).compactMap { row -> VideoPart? in
            guard let cid = row["cid"] as? Int else { return nil }
            return VideoPart(video: video, cid: cid, title: row["part"] as? String ?? video.title, duration: row["duration"] as? Int ?? video.duration)
        }
        guard !parts.isEmpty else { throw BiliError.message("视频已失效，或当前账号没有播放权限。") }
        return parts
    }

    public func tracks(for part: VideoPart) async throws -> [AudioTrack] {
        let data = try await raw("/x/player/wbi/playurl", parameters: ["bvid": part.video.bvid, "cid": String(part.cid), "fnval": "4048", "fnver": "0", "fourk": "1"], signed: true)
        guard (data["is_preview"] as? NSNumber)?.boolValue != true else { throw BiliError.message("当前账号只能试听这个视频，请检查 B 站播放权限。") }
        guard let dash = data["dash"] as? [String: Any] else { throw BiliError.message("这个视频暂时没有可用的独立音轨。") }
        return try AudioTrack.parse(dash: dash)
    }

    public func setFavorites(aid: Int, add: [Int], remove: [Int]) async throws {
        guard let csrf = cookies["bili_jct"], cookies["SESSDATA"] != nil else { throw BiliError.message("请先登录，再修改收藏。") }
        guard !add.isEmpty || !remove.isEmpty else { return }
        _ = try await raw("/x/v3/fav/resource/deal", parameters: ["rid": String(aid), "type": "2", "add_media_ids": add.map(String.init).joined(separator: ","), "del_media_ids": remove.map(String.init).joined(separator: ","), "csrf": csrf], post: true)
    }

    private static func video(_ row: [String: Any]) -> Video? {
        guard let bvid = row["bvid"] as? String, !bvid.isEmpty, let title = row["title"] as? String, let aid = row["aid"] as? Int ?? row["id"] as? Int else { return nil }
        var cleaned = title.replacingOccurrences(of: "</?em\\b[^>]*>", with: "", options: .regularExpression)
        for (entity, replacement) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] { cleaned = cleaned.replacingOccurrences(of: entity, with: replacement) }
        var cover = row["pic"] as? String ?? row["cover"] as? String ?? ""
        if cover.hasPrefix("//") { cover = "https:" + cover }
        if cover.hasPrefix("http:") { cover = "https:" + cover.dropFirst(5) }
        let coverURL = URL(string: cover)
        let owner = row["owner"] as? [String: Any] ?? row["upper"] as? [String: Any] ?? [:]
        var duration = row["duration"] as? Int ?? 0
        if let text = row["duration"] as? String {
            let pieces = text.split(separator: ":").compactMap { Int($0) }
            if !pieces.isEmpty && pieces.count <= 3 { duration = pieces.reduce(0) { $0 * 60 + $1 } }
        }
        return Video(aid: aid, bvid: bvid, title: cleaned, cover: coverURL?.scheme == "https" ? coverURL : nil, author: row["author"] as? String ?? owner["name"] as? String ?? "", duration: duration)
    }
}

private final class APIRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme == "https", request.url?.host == "api.bilibili.com" else { completionHandler(nil); return }
        completionHandler(request)
    }
}
