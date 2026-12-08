import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct BackgroundImageStore: Sendable {
    public static let maximumBytes = 40 * 1024 * 1024
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("background.png") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> CGImage? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try decode(Data(contentsOf: file, options: .mappedIfSafe))
    }

    public func save(_ data: Data) throws -> CGImage {
        let image = try decode(data)
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else {
            throw BiliError.message("暂时无法保存背景图片。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw BiliError.message("背景图片处理失败，请换一张图片。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (encoded as Data).write(to: file, options: .atomic)
        return image
    }

    public func reset() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    private func decode(_ data: Data) throws -> CGImage {
        guard data.count <= Self.maximumBytes else { throw BiliError.message("请选择小于 40 MB 的背景图片。") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw BiliError.message("无法读取这张图片，请选择其他图片。") }
        return image
    }
}
