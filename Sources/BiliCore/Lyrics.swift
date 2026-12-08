import Foundation

public struct LyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let timestamp: Double
    public let text: String
}

public struct LyricsDocument: Equatable, Sendable {
    public static let maximumBytes = 1_048_576
    public let lines: [LyricLine]
    public let plainText: String?

    public init(lrc: String) throws {
        guard lrc.utf8.count <= Self.maximumBytes else { throw LyricsError.tooLarge }
        guard !lrc.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else {
            throw LyricsError.invalidEncoding
        }
        let rows = lrc.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines)
        var entries: [(time: Double, text: String, order: Int)] = []
        var plain: [String] = []
        var offset = 0.0
        for row in rows {
            let line = row.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.lowercased().hasPrefix("[offset:"), let end = line.firstIndex(of: "]") {
                let value = line[line.index(line.startIndex, offsetBy: 8)..<end]
                if let milliseconds = Int(value), (-86_400_000...86_400_000).contains(milliseconds) {
                    offset = Double(milliseconds) / 1000
                }
                continue
            }
            if !line.hasPrefix("[") { plain.append(line); continue }
            var remainder = line[...]
            var timestamps: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]") {
                guard let time = Self.timestamp(remainder[remainder.index(after: remainder.startIndex)..<end]) else { break }
                timestamps.append(time)
                remainder = remainder[remainder.index(after: end)...]
            }
            guard !timestamps.isEmpty, remainder.first != "[" else { continue }
            let text = remainder.trimmingCharacters(in: .whitespaces)
            for time in timestamps { entries.append((time, text, entries.count)) }
        }
        // LRC positive offsets advance lyric display; apply it after reading all metadata.
        entries = entries.map { (max(0, $0.time - offset), $0.text, $0.order) }
            .sorted { $0.time == $1.time ? $0.order < $1.order : $0.time < $1.time }
        var groups: [(time: Double, texts: [String])] = []
        for entry in entries {
            if groups.last?.time != entry.time { groups.append((entry.time, [])) }
            if !entry.text.isEmpty { groups[groups.count - 1].texts.append(entry.text) }
        }
        let grouped = groups.enumerated().map { LyricLine(id: $0.offset, timestamp: $0.element.time, text: $0.element.texts.joined(separator: "\n")) }
        guard grouped.contains(where: { !$0.text.isEmpty }) || !plain.isEmpty else { throw LyricsError.noLyrics }
        lines = grouped
        plainText = grouped.isEmpty ? plain.joined(separator: "\n") : nil
    }

    public init(data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw LyricsError.tooLarge }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard !isUTF16 || data.count.isMultiple(of: 2),
              let text = String(data: data, encoding: isUTF16 ? .utf16 : .utf8) else { throw LyricsError.invalidEncoding }
        try self.init(lrc: text)
    }

    public func activeIndex(at time: Double) -> Int? {
        guard time.isFinite, time >= 0, let first = lines.first, time >= first.timestamp else { return nil }
        var low = 0
        var high = lines.count
        while low < high {
            let middle = low + (high - low) / 2
            if lines[middle].timestamp <= time { low = middle + 1 } else { high = middle }
        }
        return low - 1
    }

    private static func timestamp(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        let seconds = parts.last!.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(seconds.count), seconds[0].count == 2,
              parts.dropLast().allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCIIDigit) }),
              seconds.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }),
              seconds.count == 1 || seconds[1].count <= 3,
              let secondValue = Double(parts.last!), secondValue < 60,
              let minutes = Double(parts[parts.count - 2]) else { return nil }
        let hours = parts.count == 3 ? Double(parts[0])! : 0
        guard parts.count == 2 || minutes < 60 else { return nil }
        let total = hours * 3600 + minutes * 60 + secondValue
        return total < 86_400 ? total : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { self >= "0" && self <= "9" }
}

public enum LyricsError: LocalizedError, Equatable, Sendable {
    case tooLarge, invalidEncoding, noLyrics, invalidResponse, http(Int), retryLater

    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "歌词文件太大，请选择小于 1 MB 的文件。"
        case .invalidEncoding: return "无法读取歌词，请选择 UTF-8 或 UTF-16 编码的 LRC / 文本文件。"
        case .noLyrics: return "文件中没有可读取的歌词。请检查文字和 LRC 时间标签。"
        case .invalidResponse: return "歌词服务返回了无法读取的数据，请稍后重试。"
        case .http(let status): return "歌词服务暂时不可用（\(status)），请稍后重试。"
        case .retryLater: return "歌词服务请求较多，请稍等片刻后重试。"
        }
    }
}

public struct LyricCandidate: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let trackName: String
    public let artistName: String
    public let albumName: String
    public let duration: Double
    public let instrumental: Bool
    public let plainLyrics: String?
    public let syncedLyrics: String?
}

public actor LyricsClient {
    private let session: URLSession
    private var retryAfter = Date.distantPast

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        session = URLSession(configuration: configuration)
    }

    public func search(_ query: String) async throws -> [LyricCandidate] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        guard query.utf8.count <= 2000 else { throw LyricsError.invalidResponse }
        guard Date() >= retryAfter else { throw LyricsError.retryLater }
        try Task.checkCancellation()
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        var request = URLRequest(url: components.url!)
        request.setValue("BiliAudio/0.1 (personal local player)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw LyricsError.invalidResponse }
        if let header = response.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = Double(header), seconds.isFinite, seconds >= 0 {
                retryAfter = Date().addingTimeInterval(seconds + Double.random(in: 0...1))
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let date = formatter.date(from: header) { retryAfter = date.addingTimeInterval(Double.random(in: 0...1)) }
            }
        }
        if response.statusCode == 429 {
            retryAfter = max(retryAfter, Date().addingTimeInterval(5))
            throw LyricsError.retryLater
        }
        guard (200...299).contains(response.statusCode) else { throw LyricsError.http(response.statusCode) }
        guard response.mimeType?.lowercased() == "application/json" else { throw LyricsError.invalidResponse }
        let maximumResponseBytes = 4 * LyricsDocument.maximumBytes
        guard response.expectedContentLength <= maximumResponseBytes else { throw LyricsError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            if data.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
            guard data.count < maximumResponseBytes else { throw LyricsError.tooLarge }
            data.append(byte)
        }
        do {
            let candidates = try JSONDecoder().decode([LyricCandidate].self, from: data)
            return Array(candidates.filter { $0.duration.isFinite && $0.duration >= 0 && !$0.trackName.isEmpty }.prefix(20))
        } catch { throw LyricsError.invalidResponse }
    }
}
