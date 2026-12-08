import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import BiliCore

final class BackgroundImageTests: XCTestCase {
    private func imageData(width: Int = 80, height: Int = 40) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.7, green: 0.2, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testBackgroundSurvivesReloadAndResetPreservesOtherFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BackgroundImageStore(directory: directory)
        XCTAssertNil(try store.load())
        _ = try store.save(imageData())
        try Data("keep".utf8).write(to: directory.appendingPathComponent("other.txt"))
        let restored = try XCTUnwrap(BackgroundImageStore(directory: directory).load())
        XCTAssertEqual(restored.width, 80)
        XCTAssertEqual(restored.height, 40)
        try store.reset()
        XCTAssertNil(try store.load())
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("other.txt"), encoding: .utf8), "keep")
        XCTAssertNoThrow(try store.reset())
    }

    func testInvalidReplacementKeepsPreviousBackground() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BackgroundImageStore(directory: directory)
        _ = try store.save(imageData())
        XCTAssertThrowsError(try store.save(Data("not an image".utf8)))
        let restored = try XCTUnwrap(store.load())
        XCTAssertEqual(restored.width, 80)
        XCTAssertEqual(restored.height, 40)
    }

    func testLargeBackgroundIsDownsampledPreservingAspectRatio() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try BackgroundImageStore(directory: directory).save(imageData(width: 3000, height: 1500))
        XCTAssertEqual(image.width, 2400)
        XCTAssertEqual(image.height, 1200)
    }

    func testOversizedImageIsRejectedBeforeDecoding() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var data = try imageData()
        data.append(Data(count: 40 * 1024 * 1024 + 1))
        XCTAssertThrowsError(try BackgroundImageStore(directory: directory).save(data))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
