import Foundation

public struct AudioHTTPRange {
    public let offset: Int64
    public let totalLength: Int64
    public init(status: Int, contentRange: String?, contentLength: Int64) throws {
        if status == 200, contentLength > 0 { offset = 0; totalLength = contentLength; return }
        guard status == 206, let header = contentRange, header.hasPrefix("bytes ") else { throw BiliError.message("音频服务器未能提供有效的分段数据（\(status)）。") }
        let parts = header.dropFirst(6).split(separator: "/")
        guard parts.count == 2 else { throw BiliError.message("音频分段信息不完整。") }
        let bounds = parts[0].split(separator: "-")
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]), let total = Int64(parts[1]),
              start >= 0, end >= start, total > end, contentLength <= 0 || contentLength == end - start + 1 else { throw BiliError.message("音频分段长度无效。") }
        offset = start; totalLength = total
    }
    public static func bytesToSend(_ data: Data, offset: Int64, requestedOffset: Int64, remaining: Int64?) -> Data {
        let skip = min(Int64(data.count), max(0, requestedOffset - offset))
        let count = min(Int64(data.count) - skip, max(0, remaining ?? Int64(data.count)))
        return data.subdata(in: Int(skip)..<Int(skip + count))
    }
}
